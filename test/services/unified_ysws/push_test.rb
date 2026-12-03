require "test_helper"
require "rake"
require_relative "../../support/unified_airtable_helper"

# The push of approved ships to Battletown's YSWS submission base, against loopback stand-ins for the submission table, the Unified table (read
# only), Hack Club Auth and R2: every way it can succeed or fail, that nothing personal is kept, and that it never creates a second row.
class UnifiedYsws::PushTest < ActiveSupport::TestCase
  include UnifiedAirtableHelper

  F = UnifiedAirtableHelper::FIELD
  L = UnifiedAirtableHelper::LOOKUP
  PERSONAL = [ "Pat", "pat.example@example.com", "2010-05-04", "Home Example Street", "Unit 9", "Exampleville", "12345", "+15555550199" ].freeze

  setup { Flipper.enable(:unified_airtable) }

  def slow_client(read_timeout: 0.3) = Airtable::Client.new(config: @config.with(read_timeout: read_timeout), pacer: @pacer)

  def landed_but_unanswered = @fake.on_post { |request, fake| fake.store(request) && :hang }

  def refuses(status, body = { "error" => "SERVER" }, headers = {}) = @fake.on_post { |_request, _fake| [ status, body, headers ] }

  def push_of(ship) = UnifiedAirtablePush.find_by!(ship: ship)

  def later_run(at) = UnifiedYsws::Push.run(config: @config, lookup_config: @lookup_config, now: at, app_url: APP_URL,
                                            client: Airtable::Client.new(config: @config, pacer: @pacer),
                                            lookup_client: Airtable::Client.new(config: @lookup_config, pacer: @pacer))

  def capture_log(&block) = r2_capture_log(&block)

  # --- success ---

  test "a waiting ship: the details are read from Hack Club Auth, the Unified table is read, and one complete row is created, ticked" do
    ship = approved_ship

    result = unified_run

    assert_equal [ 1, 2 ], [ result[:pushed], result[:requests] ]
    assert_equal %w[GET], @unified.requests.map(&:verb)
    assert_equal %w[POST], @fake.requests.map(&:verb)
    assert_equal 1, @hca.requests_for("GET", "/api/v1/me").size
    fields = @fake.creates.sole.records.sole["fields"]
    assert_equal [ "ship-#{ship.id}", "Pat", "Example", "pat.example@example.com", "2010-05-04", "Home Example Street", "12345", "US", true ],
                 fields.values_at(F[:ship_id], F[:first_name], F[:last_name], F[:email], F[:birthday], F[:address_line_1], F[:zip], F[:country], F[:submit_to_unified])
    url = URI.parse(fields[F[:screenshot]].sole["url"])
    assert_equal URI.parse(@r2.url).host, url.host
    assert_includes url.path, ShipImage.find_by!(ship: ship).storage_key
    assert_equal "3600", Rack::Utils.parse_query(url.query)["X-Amz-Expires"]
    assert_equal false, @fake.creates.sole.json["typecast"]
    push = push_of(ship)
    assert_equal [ "pushed", NOW, @fake.rows.sole[:id], nil ], [ push.status, push.pushed_at, push.airtable_record_id, push.in_flight_at ]
  end

  test "nothing from Hack Club Auth or the signed link is kept: not in the outbox row, the log, a job's arguments, or the ship" do
    ship = approved_ship
    log = capture_log { unified_run }

    row = push_of(ship).attributes.values.map(&:to_s).join(" ")
    url = @fake.creates.sole.records.sole["fields"][F[:screenshot]].sole["url"]
    ([ url, FakeHca::ACCESS_TOKEN, FakeAirtable::TOKEN ] + PERSONAL).each do |secret|
      assert_not_includes row, secret
      assert_not_includes log, secret
      assert_not_includes ship.reload.attributes.to_json, secret
    end
    assert(enqueued_jobs.all? { |job| job["arguments"].blank? }, "jobs carry no arguments")
    assert_includes log, "unified.airtable run pushed=1"
  end

  test "the Unified lookup is a GET of the code URL with a handful of fields by id; another program's row is named in the duplicate justification" do
    @unified.seed(L[:code_url] => "https://github.com/octo/space-farm", L[:program] => [ "recJAMEGAM000000" ], L[:program_name] => "jame gam",
                  L[:approved_at] => "2026-10-31", L[:hours] => 13.48, L[:email] => "someone@example.com")
    approved_ship

    unified_run

    lookup = @unified.lookups.sole
    assert_equal %(FIND("github.com/octo/space-farm", LOWER({Code URL}))), lookup.query["filterByFormula"]
    assert_equal %i[code_url program approved_at hours email program_name].map { |name| L[name] }.sort, lookup.query["fields"].sort
    assert_includes @fake.rows.sole[:fields][F[:duplicate_justification]], "jame gam (approved 10/31/2026, 13.48 hours)"
    assert_equal 1, @unified.rows.size, "nothing was added to the Unified table"
  end

  test "settled rows are never sent again, and a row that is not due yet waits" do
    approved_ship(status: "pushed", pushed_at: NOW, airtable_record_id: "rec00000000000077")
    approved_ship(status: "failed", last_error_code: "exhausted")
    approved_ship(status: "skipped", last_error_code: "not_approved")
    approved_ship(status: "needs_review", last_error_code: "exhausted")
    approved_ship(next_attempt_at: NOW + 1.minute)
    approved_ship(status: "awaiting_signin", awaiting_since: NOW - 1.day, next_attempt_at: NOW + 1.hour)

    unified_run

    assert_empty @fake.requests + @unified.requests
    assert_empty @hca.requests_for("GET", "/api/v1/me")
  end

  # --- refusing to run ---

  test "with the flag off nothing is read, sent or queued" do
    ship = approved_ship
    Flipper.disable(:unified_airtable)

    result = unified_run
    UnifiedYsws::Push.enqueue(approved_ship(queued: false))

    assert_equal 1, result[:idle]
    assert_empty @fake.requests + @unified.requests
    assert_equal "pending", push_of(ship).status
    assert_equal 1, UnifiedAirtablePush.count
  end

  test "while any id of the submission base is blank the push does nothing but say not_configured once, and the rows wait" do
    ship = approved_ship
    blank = @config.with(fields: SUBMISSION_FIELDS.except(:ship_id))

    log = capture_log { @result = UnifiedYsws::Push.run(config: blank, lookup_config: @lookup_config, now: NOW) }

    assert_equal [ 1, 1 ], [ @result[:idle], @result[:halted] ]
    assert_equal 1, log.scan("not_configured").size
    assert_empty @fake.requests + @unified.requests
    assert_empty @hca.requests_for("GET", "/api/v1/me")
    assert_equal [ "pending", 0 ], [ push_of(ship).status, push_of(ship).attempts ]
    assert_not Airtable::SubmissionConfig.current.configured?, "the shipped config is blank until the owner makes the base"
    assert_equal :not_configured, UnifiedYsws::Push.health.reason
  end

  test "with no token the run does nothing, says so, and leaves every row pending" do
    ENV.delete("AIRTABLE_TOKEN")
    ship = approved_ship

    result = unified_run

    assert_equal [ 1, 1 ], [ result[:idle], result[:halted] ]
    assert_empty @fake.requests
    assert_equal "pending", push_of(ship).status
  end

  test "a ship that is not approved any more, or belongs to staff or a test player, is skipped with no request" do
    rejected = approved_ship
    rejected.update_columns(status: "rejected", approved_seconds: nil, rejection_reason: "x")
    tester = approved_ship
    tester.user.update_column(:analytics_excluded, true)

    assert_equal 2, unified_run[:skipped]
    assert_empty @fake.requests + @unified.requests
    assert_equal [ %w[skipped not_approved], %w[skipped excluded_player] ], [ rejected, tester ].map { |ship| [ push_of(ship).status, push_of(ship).last_error_code ] }
  end

  # --- what the row needs ---

  test "no screenshot, one still in Postgres, no demo link: a person looks, and nothing is asked of Hack Club Auth or Airtable" do
    none = approved_ship(screenshot: :none)
    postgres = approved_ship(screenshot: :postgres)
    no_demo = approved_ship(demo: nil)

    assert_equal 3, unified_run[:needs_review]

    assert_equal [ %w[needs_review no_screenshot], %w[needs_review screenshot_not_in_r2], %w[needs_review no_playable_url] ],
                 [ none, postgres, no_demo ].map { |ship| [ push_of(ship).status, push_of(ship).last_error_code ] }
    assert_empty @fake.requests + @unified.requests
    assert_empty @hca.requests_for("GET", "/api/v1/me")
  end

  test "no email in Hack Club Auth: a person looks, the row is never sent with a blank one" do
    ship = approved_ship
    @hca.me = [ 200, { "identity" => IDENTITY.merge("primary_email" => "not an email") } ]

    assert_equal 1, unified_run[:needs_review]
    assert_equal %w[needs_review no_email], [ push_of(ship).status, push_of(ship).last_error_code ]
    assert_empty @fake.requests
  end

  # --- waiting for a sign-in ---

  test "no stored sign-in token: the ship waits for a sign-in, retried daily, with no request anywhere" do
    ship = approved_ship(unified_player(credential: false))

    assert_equal 1, unified_run[:awaiting_signin]

    push = push_of(ship)
    assert_equal [ "awaiting_signin", "no_credential", NOW, NOW + 24.hours ], [ push.status, push.last_error_code, push.awaiting_since, push.next_attempt_at ]
    assert_empty @fake.requests + @unified.requests
    assert_empty @hca.requests_for("GET", "/api/v1/me")
  end

  test "an expired token waits too; a token Hack Club Auth refuses is forgotten and the ship waits" do
    expired = unified_player(credential: false)
    give_credential(expired, expires_at: NOW - 1.minute)
    stale = approved_ship(expired)
    refused = approved_ship(unified_player)
    @hca.me = [ 401, { "error" => "invalid_auth" } ]

    unified_run

    assert_equal %w[awaiting_signin no_credential], [ push_of(stale).status, push_of(stale).last_error_code ]
    assert_equal %w[awaiting_signin hca_unauthorized], [ push_of(refused).status, push_of(refused).last_error_code ]
    assert_not HcaCredential.exists?(user_id: refused.user_id), "a dead token is not kept"
    assert_empty @fake.requests
  end

  test "a detail missing in Hack Club Auth waits for a sign-in; signing in makes it due at once and it goes" do
    ship = approved_ship
    @hca.me = [ 200, { "identity" => IDENTITY.except("birthday") } ]

    unified_run
    assert_equal %w[awaiting_signin missing_birthday], [ push_of(ship).status, push_of(ship).last_error_code ]

    @hca.me = [ 200, { "identity" => IDENTITY.deep_dup } ]
    UnifiedYsws::Push.signed_in(ship.user)
    assert_operator push_of(ship).next_attempt_at, :<=, Time.current
    assert_enqueued_jobs 1, only: UnifiedYsws::PushJob

    later_run(Time.current + 1.second)
    assert_equal [ "pushed", nil ], [ push_of(ship).status, push_of(ship).awaiting_since ]
    assert_equal 1, @fake.rows.size
  end

  test "after the configured days of waiting a person looks" do
    ship = approved_ship(unified_player(credential: false), status: "awaiting_signin", awaiting_since: NOW - 15.days, last_error_code: "no_credential")

    unified_run

    assert_equal %w[needs_review signin_expired], [ push_of(ship).status, push_of(ship).last_error_code ]
  end

  test "with allow_incomplete on, a row missing a detail goes unticked; a screenshot and an email are still required" do
    ship = approved_ship
    @hca.me = [ 200, { "identity" => IDENTITY.except("birthday") } ]

    unified_run(config: @config.with(allow_incomplete: true))

    fields = @fake.rows.sole[:fields]
    assert_equal false, fields[F[:submit_to_unified]]
    assert_not fields.key?(F[:birthday])
    assert_equal "pushed", push_of(ship).status
  end

  test "Hack Club Auth being down backs off and ends the run; nothing is sent" do
    ship = approved_ship
    approved_ship(repo: "https://github.com/octo/moon-base")
    @hca.me = [ 503, { "error" => "down" } ]

    result = unified_run

    assert_equal 1, result[:released]
    assert_equal [ "pending", "hca_unavailable", NOW + 15.minutes ], [ push_of(ship).status, push_of(ship).last_error_code, push_of(ship).next_attempt_at ]
    assert_empty @fake.requests
  end

  # --- refusals that stop the run ---

  test "a 422 on the Unified lookup (a formula it will not take) halts the run as schema drift: no create, the row waits, the page says so" do
    ship = approved_ship
    approved_ship(repo: "https://github.com/octo/moon-base")
    @unified.on_get { [ 422, { "error" => { "type" => "INVALID_FILTER_BY_FORMULA", "message" => "bad formula" } } ] }

    result = unified_run

    assert_equal [ 1, 1 ], [ result[:halted], @unified.requests.size ]
    assert_empty @fake.requests
    assert_equal [ "pending", "invalid_request", 0 ], [ push_of(ship).status, push_of(ship).last_error_code, push_of(ship).attempts ]
    assert_equal :schema_drift, health.reason
  end

  test "a 422 on the create (a value it will not take) halts too, keeps the row, clears the in-flight mark, and cools down" do
    ship = approved_ship
    refuses(422, { "error" => { "type" => "INVALID_VALUE_FOR_COLUMN", "message" => "cannot accept pat.example@example.com" } })

    assert_equal 1, unified_run[:halted]
    assert_equal [ "pending", nil, "invalid_value" ], [ push_of(ship).status, push_of(ship).in_flight_at, push_of(ship).last_error_code ]
    assert_equal 0, @fake.rows.size

    requests = @fake.requests.size
    assert_equal 1, unified_run[:halted], "cooling down"
    assert_equal requests, @fake.requests.size
  end

  test "429 releases the row until Retry-After and ends the run; 401 halts and the next good run sends" do
    ship = approved_ship
    @unified.on_get { [ 429, { "error" => "RATE_LIMIT_REACHED" }, { "Retry-After" => "7" } ] }
    unified_run
    assert_equal [ "pending", 0, NOW + 7.seconds, "rate_limited" ], push_of(ship).then { |push| [ push.status, push.attempts, push.next_attempt_at, push.last_error_code ] }

    @fake.on_post { [ 401, { "error" => { "type" => "AUTHENTICATION_REQUIRED" } } ] }
    assert_equal 1, later_run(NOW + 10.seconds)[:halted]
    assert_equal :unauthorized, health.reason

    assert_equal 1, later_run(NOW + 20.seconds)[:pushed]
    assert_nil health
  end

  # --- never a second row ---

  test "a lost create response: no second create; after the settle time the exact Ship ID lookup finds the row and adopts it" do
    ship = approved_ship
    landed_but_unanswered

    result = unified_run(client: slow_client)
    assert_equal [ 1, 1 ], [ result[:released], @fake.rows.size ]
    push = push_of(ship)
    assert_equal [ "pending", 1, "timeout", NOW + 2.minutes ], [ push.status, push.attempts, push.last_error_code, push.next_attempt_at ]
    assert push.in_flight_at

    creates = @fake.creates.size
    later = later_run(NOW + 3.minutes)

    assert_equal [ 1, 0 ], [ later[:adopted], later[:pushed] ]
    assert_equal creates, @fake.creates.size, "nothing was created again"
    exact = @fake.lookups.last
    assert_equal %({#{F[:ship_id]}} = "ship-#{ship.id}"), exact.query["filterByFormula"]
    assert_equal [ F[:ship_id] ], exact.query["fields"]
    assert_equal [ "pushed", @fake.rows.sole[:id], nil ], push.reload.then { |row| [ row.status, row.airtable_record_id, row.in_flight_at ] }
  end

  test "a 5xx where the row did not land: the exact lookup finds nothing and the row is created once" do
    ship = approved_ship
    refuses(503)

    unified_run
    assert push_of(ship).in_flight_at

    later_run(NOW + 3.minutes)

    assert_equal 1, @fake.rows.size
    assert_equal "pushed", push_of(ship).status
  end

  test "an exact lookup that finds two rows (a duplicate already) goes to a person" do
    ship = approved_ship(in_flight_at: NOW - 10.minutes, attempts: 1)
    2.times { @fake.seed(F[:ship_id] => "ship-#{ship.id}") }

    assert_equal 1, unified_run[:needs_review]
    assert_equal %w[needs_review duplicate_rows], [ push_of(ship).status, push_of(ship).last_error_code ]
    assert_empty @fake.creates
  end

  test "another ship's row is never adopted: the key is exact" do
    other = approved_ship(queued: false)
    ship = approved_ship(in_flight_at: NOW - 10.minutes, attempts: 1)
    @fake.seed(F[:ship_id] => "ship-#{other.id}")
    @fake.seed(F[:ship_id] => "ship-#{ship.id}0")

    unified_run

    assert_equal "pushed", push_of(ship).status
    assert_equal 3, @fake.rows.size, "a new row: neither near miss was taken"
  end

  test "a lookup that keeps failing while a create may have landed sends the row to a person, never to a blind create" do
    ship = approved_ship(in_flight_at: NOW - 10.minutes, attempts: @config.max_attempts - 1)
    @fake.on_get { [ 500, { "error" => "SERVER" } ] }

    assert_equal 1, unified_run[:needs_review]
    assert_equal %w[needs_review ambiguous_no_lookup], [ push_of(ship).status, push_of(ship).last_error_code ]
    assert_empty @fake.creates
  end

  test "an ambiguous create that runs out of attempts needs review; a refused connection backs off and clears the mark" do
    ambiguous = approved_ship(attempts: @config.max_attempts - 1)
    refuses(502)
    unified_run
    assert_equal %w[needs_review exhausted], [ push_of(ambiguous).status, push_of(ambiguous).last_error_code ]

    ship = approved_ship(repo: "https://github.com/octo/moon-base")
    unified_run(client: Airtable::Client.new(config: @config.with(base_url: "http://127.0.0.1:9"), pacer: @pacer))
    assert_equal [ "pending", 1, "connection_failed", nil ], push_of(ship).then { |push| [ push.status, push.attempts, push.last_error_code, push.in_flight_at ] }
  end

  # --- create only ---

  test "only GET and POST on the submission path and only GET on the Unified path: never PATCH, PUT or DELETE, never a write to Unified" do
    approved_ship
    approved_ship(repo: "https://github.com/octo/moon-base", attempts: 1, in_flight_at: NOW - 10.minutes)
    refuses(503)

    unified_run
    later_run(NOW + 1.day)

    assert_equal %w[GET POST], @fake.requests.map(&:verb).uniq.sort
    assert_equal %w[GET], @unified.requests.map(&:verb).uniq
    assert_raises(ArgumentError) { Airtable::Client.new(config: @lookup_config, pacer: @pacer).create_records([ { L[:code_url] => "x" } ]) }
    assert_empty Airtable::Client.public_instance_methods(false).grep(/update|delete|upsert|patch|put|destroy/)
  end

  # --- pacing, the lock, the cap, the logs ---

  test "requests are at least a second apart, so with the NPS push (4 a second) the base never sees more than 5" do
    3.times { |index| approved_ship(repo: "https://github.com/octo/game-#{index}") }
    now = 10.0
    waits = []
    pacer = Airtable::Pacer.new(1.0, clock: -> { now }, sleeper: ->(seconds) { waits << seconds.round(3); now += seconds })

    unified_run(client: Airtable::Client.new(config: @config, pacer: pacer), lookup_client: Airtable::Client.new(config: @lookup_config, pacer: pacer))

    assert_equal 6, @fake.requests.size + @unified.requests.size
    assert_equal [ 1.0 ] * 5, waits
    assert_operator 1 / Airtable::SubmissionConfig.current.min_interval + 1 / Airtable::Config.current.min_interval, :<=, 5
  end

  test "a run handles at most run_cap ships, and two runs never overlap" do
    3.times { |index| approved_ship(repo: "https://github.com/octo/game-#{index}") }
    unified_run(config: @config.with(run_cap: 2))
    assert_equal 2, UnifiedAirtablePush.where(status: "pushed").count

    info = ActiveRecord::Base.connection.raw_connection.conninfo_hash.slice(:host, :hostaddr, :port, :user, :password, :dbname).compact
    other = PG.connect(info)
    other.exec("SELECT pg_advisory_lock(#{UnifiedYsws::Push::LOCK_KEY})")
    requests = @fake.requests.size
    assert_equal 1, unified_run[:idle]
    assert_equal requests, @fake.requests.size
  ensure
    other&.close
  end

  test "log lines hold counts and codes only, whatever fails" do
    user = unified_player
    approved_ship(user, description: "SECRETDESCRIPTION")
    approved_ship(user, repo: "https://github.com/octo/moon-base", description: "SECRETDESCRIPTION")
    refuses(500, { "error" => { "message" => "pat.example@example.com SECRETDESCRIPTION" } })

    log = capture_log do
      unified_run
      @hca.me = [ 200, { "identity" => IDENTITY.except("addresses") } ]
      later_run(NOW + 1.day)
      ENV.delete("AIRTABLE_TOKEN")
      unified_run
    end

    assert_includes log, "unified.airtable run"
    ([ FakeAirtable::TOKEN, FakeHca::ACCESS_TOKEN, "SECRETDESCRIPTION", "github.com/octo", "Player Example" ] + PERSONAL).each { |secret| assert_not_includes log, secret }
  end

  # --- queueing, the backfill, the rake tasks, privacy ---

  test "enqueue writes one row per approved ship, for included players only, however often it is called, and a failure is swallowed" do
    ship = approved_ship(queued: false)
    staff = approved_ship(queued: false)
    staff.user.update_column(:analytics_excluded, true)

    3.times { UnifiedYsws::Push.enqueue(ship) }
    UnifiedYsws::Push.enqueue(staff)
    assert_equal [ ship.id ], UnifiedAirtablePush.pluck(:ship_id)
    assert_enqueued_jobs 3, only: UnifiedYsws::PushJob

    log = capture_log do
      stub_method(UnifiedAirtablePush, :create_or_find_by!, ->(*) { raise ActiveRecord::StatementInvalid, "boom pat.example@example.com" }) do
        assert_nil UnifiedYsws::Push.enqueue(approved_ship(queued: false))
      end
    end
    assert_includes log, "unified.airtable enqueue failed (ActiveRecord::StatementInvalid)"
    assert_not_includes log, "pat.example@example.com"
  end

  test "a deleted person's waiting ships are gone with them, so nothing of theirs is ever sent later" do
    ship = approved_ship
    approved_ship(ship.user, repo: "https://github.com/octo/moon-base", status: "awaiting_signin", awaiting_since: NOW, next_attempt_at: NOW - 1.minute)
    subject = Privacy::TokenVerifier::Subject.new(emails: [], slack_id: nil, identity_id: ship.user.hca_uid)

    Privacy::Deleter.new(subject).call(dry_run: false)

    assert_equal 0, UnifiedAirtablePush.count
    unified_run
    assert_empty @fake.requests + @unified.requests
    assert_empty @hca.requests_for("GET", "/api/v1/me")
  end

  test "the backfill is a dry run unless asked, skips staff and test players, and is safe to repeat" do
    ship = approved_ship(queued: false)
    staff = approved_ship(queued: false)
    staff.user.update_column(:analytics_excluded, true)
    old = approved_ship(queued: false, reviewed_at: NOW - 30.days)

    dry = UnifiedYsws::Push.backfill
    assert_equal [ false, 2, 0, 1 ], [ dry.applied, dry.to_create, dry.created, dry.excluded ]
    assert_equal 0, UnifiedAirtablePush.count

    assert_equal 1, UnifiedYsws::Push.backfill(apply: true, since: NOW - 7.days).created
    assert_equal [ ship.id ], UnifiedAirtablePush.pluck(:ship_id)
    assert_equal 1, UnifiedYsws::Push.backfill(apply: true).created
    assert_equal [ old.id, ship.id ].sort, UnifiedAirtablePush.pluck(:ship_id).sort
    assert_equal 0, UnifiedYsws::Push.backfill(apply: true).created
  end

  test "the rake tasks: the backfill prints counts only; a push that is not configured is a failed, recorded run" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("unified:push")
    approved_ship(queued: false)

    out, = capture_io { Rake::Task["unified:backfill"].tap(&:reenable).invoke }
    assert_equal "unified:backfill dry run (APPLY=1 to write) to_create=1 created=0 excluded_staff_and_test=0\n", out

    exited = nil
    out, = capture_io do
      Rake::Task["unified:push"].tap(&:reenable).invoke
    rescue SystemExit => error
      exited = error
    end
    assert_includes out, "unified:push"
    assert_equal 1, exited.status, "the shipped config is blank: a halted run, so the monitor goes red"
    assert_equal [ "failed", 1, 1 ], JobRun.find_by!(name: "unified:push").then { |run| [ run.status, run.counts["idle"], run.counts["halted"] ] }

    out, = capture_io { Rake::Task["unified:retry_failed"].tap(&:reenable).invoke }
    assert_equal "unified:retry_failed requeued=0\n", out
  end

  test "counts and health are what the admin page reads" do
    approved_ship(in_flight_at: NOW)
    approved_ship(status: "failed", last_error_code: "exhausted")
    approved_ship(status: "awaiting_signin", awaiting_since: NOW, last_error_code: "no_credential")

    assert_equal({ pending: 1, awaiting_signin: 1, pushed: 0, failed: 1, skipped: 0, needs_review: 0, in_flight: 1 }, UnifiedYsws::Push.counts)
  end
end
