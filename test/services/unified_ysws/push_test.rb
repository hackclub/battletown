require "test_helper"
require "rake"
require_relative "../../support/unified_airtable_helper"

# The push of approved ships to the Approved Projects table against a loopback stand-in: every way it can succeed or fail, that it only ever
# POSTs a create or GETs a lookup, and that it never creates a second row. Never the real Airtable.
class UnifiedYsws::PushTest < ActiveSupport::TestCase
  include UnifiedAirtableHelper

  F = UnifiedAirtableHelper::FIELD

  setup { Flipper.enable(:unified_airtable) }

  def slow_client(read_timeout: 0.3) = Airtable::Client.new(config: @config.with(read_timeout: read_timeout), pacer: @pacer)

  def landed_but_unanswered = @fake.on_post { |request, fake| fake.store(request) && :hang }

  def refuses(status, body = { "error" => "SERVER" }, headers = {}) = @fake.on_post { |_request, _fake| [ status, body, headers ] }

  # --- success ---

  test "each waiting ship is looked up, then created once, and its outbox row keeps the record id" do
    ships = [ approved_ship, approved_ship(repo: "https://github.com/octo/moon-base") ]

    result = unified_run

    assert_equal [ 2, 4 ], [ result[:pushed], result[:requests] ]
    assert_equal %w[GET POST GET POST], @fake.requests.map(&:verb)
    assert_equal [ 1, 1 ], @fake.creates.map { |request| request.records.size }
    pushes = ships.map { |ship| UnifiedAirtablePush.find_by!(ship: ship) }
    assert(pushes.all? { |push| push.status == "pushed" && push.pushed_at == NOW && push.in_flight_at.nil? && push.attempts.zero? })
    assert_equal @fake.rows.map { |row| row[:id] }, pushes.map(&:airtable_record_id)
    assert_equal [ "https://github.com/octo/space-farm", "https://github.com/octo/moon-base" ], @fake.rows.map { |row| row[:fields][F[:code_url]] }
  end

  test "the create carries typecast off and only mapped fields; the lookup asks for the code URL and a handful of fields, by id" do
    ship = approved_ship

    unified_run

    create = @fake.creates.sole
    assert_equal false, create.json["typecast"]
    assert_equal UnifiedYsws::Row.fields(ship.reload, lookup: UnifiedYsws::Lookup.new([], ship: ship, key: "github.com/octo/space-farm", config: @config),
                                         config: @config, app_url: APP_URL), create.records.sole["fields"]
    lookup = @fake.lookups.sole
    assert_equal %(FIND("github.com/octo/space-farm", LOWER({Code URL}))), lookup.query["filterByFormula"]
    assert_equal [ F[:code_url], F[:program], F[:approved_at], F[:hours], F[:email], @config.read_field(:program_name) ].sort, lookup.query["fields"].sort
    assert_equal [ "20", "true" ], [ lookup.query["maxRecords"], lookup.query["returnFieldsByFieldId"] ]
  end

  test "another program's record of the same code URL is named in the duplicate justification of the new row" do
    @fake.seed(F[:code_url] => "https://github.com/octo/space-farm", F[:program] => [ "recJAMEGAM000000" ], @config.read_field(:program_name) => "jame gam",
               F[:approved_at] => "2026-10-31", F[:hours] => 13.48, F[:email] => "someone@example.com")
    approved_ship

    assert_equal 1, unified_run[:pushed]

    created = @fake.rows.last[:fields]
    assert_includes created[F[:duplicate_justification]], "jame gam (approved 10/31/2026, 13.48 hours)"
    assert_equal 2, @fake.rows.size, "the other program's row is untouched and only one row was added"
  end

  test "a pushed, failed, skipped or needs_review row is never sent again, and a row that is not due yet waits" do
    approved_ship(status: "pushed", pushed_at: NOW, airtable_record_id: "rec00000000000077")
    approved_ship(status: "failed", last_error_code: "invalid_value")
    approved_ship(status: "skipped", last_error_code: "not_approved")
    approved_ship(status: "needs_review", last_error_code: "exhausted")
    approved_ship(next_attempt_at: NOW + 1.minute)

    unified_run

    assert_empty @fake.requests
  end

  # --- the flag, the token, the triggers' guards ---

  test "with the unified_airtable flag off nothing is sent, nothing is queued, and waiting rows stay" do
    ship = approved_ship
    Flipper.disable(:unified_airtable)

    result = unified_run
    UnifiedYsws::Push.enqueue(approved_ship(queued: false))

    assert_equal 1, result[:idle]
    assert_empty @fake.requests
    assert_equal "pending", UnifiedAirtablePush.find_by!(ship: ship).status
    assert_equal 1, UnifiedAirtablePush.count, "no row was queued while the flag was off"
    assert_no_enqueued_jobs only: UnifiedYsws::PushJob
  end

  test "with no token the run does nothing, says so, and leaves every row pending" do
    ENV.delete("AIRTABLE_TOKEN")
    ship = approved_ship

    result = unified_run

    assert_equal [ 1, 1 ], [ result[:idle], result[:halted] ]
    assert_empty @fake.requests
    assert_equal "pending", UnifiedAirtablePush.find_by!(ship: ship).status
    assert_equal :no_token, UnifiedYsws::Push.health.reason
  end

  test "a ship that is not approved any more, or belongs to staff or a test player, is skipped with no request" do
    rejected = approved_ship
    rejected.update_columns(status: "rejected", approved_seconds: nil, rejection_reason: "x")
    tester = approved_ship
    tester.user.update_column(:analytics_excluded, true)

    result = unified_run

    assert_equal 2, result[:skipped]
    assert_empty @fake.requests
    assert_equal [ %w[skipped not_approved], %w[skipped excluded_player] ],
                 [ rejected, tester ].map { |ship| UnifiedAirtablePush.find_by!(ship: ship).then { |push| [ push.status, push.last_error_code ] } }
  end

  test "enqueue writes one row per approved ship, for included players only, however often it is called, and nudges the job" do
    ship = approved_ship(queued: false)
    staff = approved_ship(queued: false)
    staff.user.update_column(:analytics_excluded, true)
    draft = approved_ship(queued: false)
    draft.update_columns(status: "submitted", approved_seconds: nil)

    3.times { UnifiedYsws::Push.enqueue(ship) }
    UnifiedYsws::Push.enqueue(staff)
    UnifiedYsws::Push.enqueue(draft.reload)

    assert_equal [ ship.id ], UnifiedAirtablePush.pluck(:ship_id)
    assert_enqueued_jobs 3, only: UnifiedYsws::PushJob
  end

  test "a failure while queueing is logged by class and swallowed" do
    ship = approved_ship(queued: false)
    log = StringIO.new
    stub_method(UnifiedAirtablePush, :create_or_find_by!, ->(*) { raise ActiveRecord::StatementInvalid, "boom octo@example.com" }) do
      with_logger(log) { assert_nil UnifiedYsws::Push.enqueue(ship) }
    end

    assert_includes log.string, "unified.airtable enqueue failed (ActiveRecord::StatementInvalid)"
    assert_not_includes log.string, "octo@example.com"
  end

  # --- refusals that stop the run ---

  test "429 on the lookup releases the row until Retry-After, counts no attempt, creates nothing and ends the run" do
    first = approved_ship
    approved_ship(repo: "https://github.com/octo/moon-base")
    @fake.on_get { [ 429, { "error" => "RATE_LIMIT_REACHED" }, { "Retry-After" => "7" } ] }

    result = unified_run

    assert_equal [ 1, 1 ], [ result[:released], @fake.requests.size ]
    push = UnifiedAirtablePush.find_by!(ship: first)
    assert_equal [ "pending", 0, NOW + 7.seconds, "rate_limited" ], [ push.status, push.attempts, push.next_attempt_at, push.last_error_code ]
  end

  test "401 halts the run and leaves the row untouched; the next good run sends it and clears the halt" do
    ship = approved_ship
    @fake.on_get { [ 401, { "error" => { "type" => "AUTHENTICATION_REQUIRED" } } ] }

    assert_equal 1, unified_run[:halted]
    assert_equal :unauthorized, UnifiedYsws::Push.health.reason
    assert_equal [ "pending", 0 ], UnifiedAirtablePush.find_by!(ship: ship).then { |push| [ push.status, push.attempts ] }

    assert_equal 1, unified_run[:pushed]
    assert_nil UnifiedYsws::Push.health
  end

  test "an unknown field on the create means the table changed: halt as schema_drift, keep the row, cool down, never touch the schema" do
    ship = approved_ship
    refuses(422, { "error" => { "type" => "UNKNOWN_FIELD_NAME", "message" => "Unknown field name: fldX" } })

    assert_equal 1, unified_run[:halted]
    push = UnifiedAirtablePush.find_by!(ship: ship)
    assert_equal [ "pending", nil, "unknown_field" ], [ push.status, push.in_flight_at, push.last_error_code ]
    assert_equal :schema_drift, UnifiedYsws::Push.health.reason

    requests = @fake.requests.size
    assert_equal 1, unified_run[:halted], "cooling down"
    assert_equal requests, @fake.requests.size
  end

  test "a value Airtable will not take fails that one ship with a code, nothing is created, and the next ship still goes" do
    bad = approved_ship
    good = approved_ship(repo: "https://github.com/octo/moon-base")
    refuses(422, { "error" => { "type" => "INVALID_VALUE_FOR_COLUMN", "message" => "Field cannot accept octo@example.com" } })

    result = unified_run

    assert_equal [ 1, 1 ], [ result[:failed], result[:pushed] ]
    assert_equal [ "failed", "invalid_value", nil ], UnifiedAirtablePush.find_by!(ship: bad).then { |push| [ push.status, push.last_error_code, push.in_flight_at ] }
    assert_equal "pushed", UnifiedAirtablePush.find_by!(ship: good).status
    assert_equal 1, @fake.rows.size
  end

  test "retry_failed puts refused ships back, and only those" do
    failed = approved_ship(status: "failed", attempts: 3, last_error_code: "invalid_value")
    pushed = approved_ship(status: "pushed", pushed_at: NOW, airtable_record_id: "rec00000000000077")

    assert_equal 1, UnifiedYsws::Push.retry_failed(now: NOW)

    assert_equal [ "pending", 0, nil ], UnifiedAirtablePush.find_by!(ship: failed).then { |push| [ push.status, push.attempts, push.last_error_code ] }
    assert_equal "pushed", UnifiedAirtablePush.find_by!(ship: pushed).status
  end

  # --- never a second row ---

  test "a read timeout after the server stored the row: no second create, the next run finds it by the lookup and adopts it" do
    ship = approved_ship
    landed_but_unanswered

    result = unified_run(client: slow_client)

    assert_equal [ 1, 1 ], [ result[:released], @fake.rows.size ]
    push = UnifiedAirtablePush.find_by!(ship: ship)
    assert_equal [ "pending", 1, "timeout", NOW + 2.minutes ], [ push.status, push.attempts, push.last_error_code, push.next_attempt_at ]
    assert push.in_flight_at

    creates = @fake.creates.size
    later = UnifiedYsws::Push.run(config: @config, now: NOW + 3.minutes, app_url: APP_URL, client: Airtable::Client.new(config: @config, pacer: @pacer))

    assert_equal [ 1, 0 ], [ later[:adopted], later[:pushed] ]
    assert_equal creates, @fake.creates.size, "nothing was created again"
    assert_equal [ "pushed", @fake.rows.sole[:id], nil ], push.reload.then { |row| [ row.status, row.airtable_record_id, row.in_flight_at ] }
  end

  test "a 5xx where the row did not land: after the settle time the lookup finds nothing and the row is created once" do
    ship = approved_ship
    refuses(503)

    unified_run
    assert_equal 0, @fake.rows.size
    assert UnifiedAirtablePush.find_by!(ship: ship).in_flight_at

    UnifiedYsws::Push.run(config: @config, now: NOW + 3.minutes, app_url: APP_URL, client: Airtable::Client.new(config: @config, pacer: @pacer))

    assert_equal 1, @fake.rows.size
    assert_equal "pushed", UnifiedAirtablePush.find_by!(ship: ship).status
  end

  test "a lookup that keeps failing while a create may have landed sends the row to a person, never to a blind create" do
    ship = approved_ship(in_flight_at: NOW - 10.minutes, attempts: @config.max_attempts - 1)
    @fake.on_get { [ 500, { "error" => "SERVER" } ] }

    result = unified_run

    assert_equal [ 1, 0 ], [ result[:needs_review], @fake.creates.size ]
    assert_equal [ "needs_review", "ambiguous_no_lookup" ], UnifiedAirtablePush.find_by!(ship: ship).then { |push| [ push.status, push.last_error_code ] }
  end

  test "an ambiguous create that runs out of attempts needs review, it does not fail" do
    ship = approved_ship(attempts: @config.max_attempts - 1)
    refuses(502)

    assert_equal 1, unified_run[:needs_review]
    assert_equal [ "needs_review", "exhausted" ], UnifiedAirtablePush.find_by!(ship: ship).then { |push| [ push.status, push.last_error_code ] }
  end

  test "a refused connection backs the row off, clears the in-flight mark (nothing was sent) and ends the run" do
    ship = approved_ship
    dead = Airtable::Client.new(config: @config.with(base_url: "http://127.0.0.1:9"), pacer: @pacer)

    result = unified_run(client: dead)

    assert_equal 1, result[:released]
    push = UnifiedAirtablePush.find_by!(ship: ship)
    assert_equal [ "pending", 1, "connection_failed", NOW + 2.minutes, nil ], [ push.status, push.attempts, push.last_error_code, push.next_attempt_at, push.in_flight_at ]
  end

  test "a definite failure that never ends is failed as exhausted, not needs_review" do
    ship = approved_ship(attempts: @config.max_attempts - 1)

    unified_run(client: Airtable::Client.new(config: @config.with(base_url: "http://127.0.0.1:9"), pacer: @pacer))

    assert_equal [ "failed", "exhausted" ], UnifiedAirtablePush.find_by!(ship: ship).then { |push| [ push.status, push.last_error_code ] }
  end

  test "a row that cannot be built fails with build_failed and the run goes on" do
    broken = approved_ship
    fine = approved_ship(repo: "https://github.com/octo/moon-base")
    calls = 0
    original = UnifiedYsws::Row.method(:fields)
    builder = lambda do |ship, **options|
      calls += 1
      raise ArgumentError, "octo@example.com" if ship.id == broken.id

      original.call(ship, **options)
    end

    stub_method(UnifiedYsws::Row, :fields, builder) { unified_run }

    assert_equal 2, calls
    assert_equal [ "failed", "build_failed" ], UnifiedAirtablePush.find_by!(ship: broken).then { |push| [ push.status, push.last_error_code ] }
    assert_equal "pushed", UnifiedAirtablePush.find_by!(ship: fine).status
  end

  # --- create only ---

  test "the push only ever POSTs a create and GETs a lookup on the Approved Projects path: never PATCH, PUT or DELETE" do
    approved_ship
    approved_ship(repo: "https://github.com/octo/moon-base", attempts: 1, in_flight_at: NOW - 10.minutes)
    refuses(503)

    unified_run
    UnifiedYsws::Push.run(config: @config, now: NOW + 1.day, app_url: APP_URL, client: Airtable::Client.new(config: @config, pacer: @pacer))

    assert_not_empty @fake.requests
    assert_equal %w[GET POST], @fake.requests.map(&:verb).uniq.sort
    assert(@fake.requests.all? { |request| request.path == @config.records_path })
    assert_empty Airtable::Client.public_instance_methods(false).grep(/update|delete|upsert|patch|put|destroy/)
  end

  # --- pacing, the lock, the cap, the logs ---

  test "requests are at least min_interval apart, and the default pace is one a second so the base's five are never exceeded with the NPS push" do
    3.times { |index| approved_ship(repo: "https://github.com/octo/game-#{index}") }
    now = 10.0
    waits = []
    pacer = Airtable::Pacer.new(1.0, clock: -> { now }, sleeper: ->(seconds) { waits << seconds.round(3); now += seconds })

    unified_run(client: Airtable::Client.new(config: @config, pacer: pacer))

    assert_equal 6, @fake.requests.size
    assert_equal [ 1.0 ] * 5, waits
    assert_operator Airtable::UnifiedConfig.current.min_interval, :>=, 1.0
    assert_operator 1 / Airtable::UnifiedConfig.current.min_interval + 1 / Airtable::Config.current.min_interval, :<=, 5
  end

  test "a run handles at most run_cap ships" do
    3.times { |index| approved_ship(repo: "https://github.com/octo/game-#{index}") }

    unified_run(config: @config.with(run_cap: 2))

    assert_equal 2, UnifiedAirtablePush.where(status: "pushed").count
  end

  test "two runs never overlap: while one holds the lock, the other does nothing" do
    approved_ship
    # A second session (the test's own would share the lock), on the same conninfo so it works over CI's TCP login too.
    info = ActiveRecord::Base.connection.raw_connection.conninfo_hash.slice(:host, :hostaddr, :port, :user, :password, :dbname).compact
    other = PG.connect(info)
    other.exec("SELECT pg_advisory_lock(#{UnifiedYsws::Push::LOCK_KEY})")

    assert_equal 1, unified_run[:idle]
    assert_empty @fake.requests
  ensure
    other&.close
  end

  test "log lines hold counts and codes only: no token, email, URL, name or description, whatever fails" do
    user = unified_player(email: "octo@example.com")
    approved_ship(user, description: "SECRETDESCRIPTION")
    approved_ship(user, repo: "https://github.com/octo/moon-base", description: "SECRETDESCRIPTION")
    log = StringIO.new
    refuses(422, { "error" => { "type" => "INVALID_VALUE_FOR_COLUMN", "message" => "cannot accept octo@example.com" } })
    refuses(500, { "error" => { "message" => "octo@example.com SECRETDESCRIPTION" } })

    with_logger(log) do
      unified_run
      ENV.delete("AIRTABLE_TOKEN")
      unified_run
    end

    assert_includes log.string, "unified.airtable run"
    [ FakeAirtable::TOKEN, "octo@example.com", "SECRETDESCRIPTION", "github.com/octo", "Player Example" ].each { |secret| assert_not_includes log.string, secret }
  end

  # --- the backfill and the rake tasks ---

  test "the backfill is a dry run unless asked, skips staff and test players, and is safe to repeat" do
    ship = approved_ship(queued: false)
    staff = approved_ship(queued: false)
    staff.user.update_column(:analytics_excluded, true)
    old = approved_ship(queued: false, reviewed_at: NOW - 30.days)

    dry = UnifiedYsws::Push.backfill
    assert_equal [ false, 2, 0, 1 ], [ dry.applied, dry.to_create, dry.created, dry.excluded ]
    assert_equal 0, UnifiedAirtablePush.count

    since = UnifiedYsws::Push.backfill(apply: true, since: NOW - 7.days)
    assert_equal [ true, 1, 1 ], [ since.applied, since.to_create, since.created ]
    assert_equal [ ship.id ], UnifiedAirtablePush.pluck(:ship_id)

    all = UnifiedYsws::Push.backfill(apply: true)
    assert_equal [ 1, 1 ], [ all.to_create, all.created ]
    assert_equal [ old.id, ship.id ].sort, UnifiedAirtablePush.pluck(:ship_id).sort
    assert_equal 0, UnifiedYsws::Push.backfill(apply: true).created
  end

  test "the rake tasks: the backfill prints counts only and writes nothing without APPLY; a push with no token is a failed, recorded run" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("unified:push")
    approved_ship(queued: false)

    out, = capture_io { Rake::Task["unified:backfill"].tap(&:reenable).invoke }
    assert_equal "unified:backfill dry run (APPLY=1 to write) to_create=1 created=0 excluded_staff_and_test=0\n", out
    assert_equal 0, UnifiedAirtablePush.count

    ENV.delete("AIRTABLE_TOKEN")
    exited = nil
    out, = capture_io do
      Rake::Task["unified:push"].tap(&:reenable).invoke
    rescue SystemExit => error
      exited = error
    end
    assert_includes out, "unified:push"
    assert_equal 1, exited.status
    run = JobRun.find_by!(name: "unified:push")
    assert_equal [ "failed", 1, 1 ], [ run.status, run.counts["idle"], run.counts["halted"] ]

    out, = capture_io { Rake::Task["unified:retry_failed"].tap(&:reenable).invoke }
    assert_equal "unified:retry_failed requeued=0\n", out
  end

  test "counts and health are what the admin page reads: by status, plus the maybe-created ones" do
    approved_ship(in_flight_at: NOW)
    approved_ship(status: "failed", last_error_code: "invalid_value")

    assert_equal({ pending: 1, pushed: 0, failed: 1, skipped: 0, needs_review: 0, in_flight: 1 }, UnifiedYsws::Push.counts)
    assert_nil UnifiedYsws::Push.health
  end

  private

  def with_logger(io)
    was = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    yield
  ensure
    Rails.logger = was
  end
end
