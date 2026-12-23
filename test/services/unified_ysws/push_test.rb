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

  def later_run(at) = UnifiedYsws::Push.run(config: @config, lookup_config: @lookup_config, now: at,
                                            client: Airtable::Client.new(config: @config, pacer: @pacer),
                                            lookup_client: Airtable::Client.new(config: @lookup_config, pacer: @pacer))

  def capture_log(&block) = r2_capture_log(&block)

  # --- success ---

  test "a waiting ship: the details are read from Hack Club Auth, the Unified table is read, and one complete row is created, ticked" do
    ship = approved_ship

    result = unified_run

    assert_equal [ 1, 2 ], [ result[:pushed], result[:requests] ]
    assert_equal %w[POST], @unified.requests.map(&:verb), "one read-only search of the Unified table"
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
    log = capture_log do
      # Every way a push job gets queued (an approval, a sign-in), around a real run that fetched the details: their arguments are checked below.
      travel_to(NOW - 1.minute) { UnifiedYsws::Push.enqueue(approved_ship(ship.user, repo: "https://github.com/octo/moon-base", queued: false)) }
      unified_run
      approved_ship(ship.user, repo: "https://github.com/octo/third", status: "awaiting_signin", awaiting_since: NOW, next_attempt_at: NOW + 1.day,
                               last_error_code: "no_credential")
      UnifiedYsws::Push.signed_in(ship.user)
    end

    row = push_of(ship).attributes.values.map(&:to_s).join(" ")
    urls = @fake.creates.map { |create| create.records.sole["fields"][F[:screenshot]].sole["url"] }
    jobs = enqueued_jobs.select { |job| job["job_class"] == "UnifiedYsws::PushJob" }
    assert_equal 2, jobs.size, "an approval and a sign-in each queued the job"
    assert_equal [ [], [] ], jobs.map { |job| job["arguments"] }, "the job carries no arguments at all"
    assert_equal 2, urls.size
    (urls + [ FakeHca::ACCESS_TOKEN, FakeAirtable::TOKEN ] + PERSONAL).each do |secret|
      assert_not_includes row, secret
      assert_not_includes log, secret
      assert_not_includes ship.reload.attributes.to_json, secret
      assert_not_includes jobs.map { |job| job.slice("job_class", "arguments") }.inspect, secret
    end
    assert_includes log, "unified.airtable run pushed=2"
  end

  test "the Unified search is one POST to listRecords with the formula in the body and a handful of fields by id; an older other-program row is named in the duplicate justification" do
    @unified.seed(L[:code_url] => "https://github.com/octo/space-farm", L[:program] => [ "recJAMEGAM000000" ], L[:program_name] => "jame gam",
                  L[:approved_at] => "2026-10-31", L[:hours] => 13.48, L[:email] => "someone@example.com")
    approved_ship

    unified_run

    search = @unified.searches.sole
    assert_empty @unified.lookups, "no GET"
    assert_empty search.query, "nothing, the email least of all, travels in the URL"
    assert_equal %(OR(FIND("github.com/octo/space-farm", LOWER({Code URL})), FIND("octo.example.org/space-farm", LOWER({Playable URL})), LOWER({Email}) = "pat.example@example.com")),
                 search.json["filterByFormula"]
    assert_equal Airtable::UnifiedLookupConfig::LOGICAL_FIELDS.map { |name| L[name] }.sort, search.json["fields"].sort
    assert_includes @fake.rows.sole[:fields][F[:duplicate_justification]], "jame gam (approved 10/31/2026, 13.48 hours)"
    assert_equal 1, @unified.rows.size, "nothing was added to the Unified table"
  end

  # A ship in the shape of ship 21 (a different repository, the same playable link as another program's record): its window is 11/20 to 11/24.
  def other_program_record(approved: "2026-11-25", name: "Scraps v2", code: "https://github.com/someone/elsewhere", playable: "https://octo.example.org/space-farm/", hours: 5.3, **extra)
    @unified.seed({ L[:code_url] => code, L[:playable_url] => playable, L[:program] => [ "recSCRAPSV20000000" ], L[:program_name] => name, L[:approved_at] => approved, L[:hours] => hours,
                    L[:email] => "pat.example@example.com" }.merge(extra).compact)
  end

  test "a possible double claim with no reason typed at approval is not sent: the row waits for a person as possible_double_claim, and a try again searches again" do
    id = other_program_record
    ship = approved_ship

    result = unified_run

    assert_equal [ 1, 0 ], [ result[:needs_review], result[:pushed] ]
    assert_empty @fake.requests, "nothing was sent to the submission table"
    assert_equal [ "needs_review", "possible_double_claim" ], [ push_of(ship).status, push_of(ship).last_error_code ]
    assert_equal 1, @unified.searches.size

    # The record goes away (or the person looks), then "Try again": the same path, searched afresh.
    @unified.rows.clear
    push_of(ship).resolve_as_missing!(now: NOW)
    assert_equal 1, unified_run[:pushed]
    assert_equal 2, @unified.searches.size
    assert_not_includes @fake.rows.sole[:fields].to_s, id
  end

  test "a ship approved with only the unchecked-check reason still parks when the push finds a possible double claim: that reason is not one for the double claim" do
    other_program_record
    ship = approved_ship
    ship.update_columns(approval_overrides: { "double_claim_unchecked" => "Looked in Airtable by hand, nothing there" })

    result = unified_run

    assert_equal [ 1, 0 ], [ result[:needs_review], result[:pushed] ]
    assert_equal [ "needs_review", "possible_double_claim" ], [ push_of(ship).status, push_of(ship).last_error_code ]
    assert_empty @fake.requests
  end

  test "a possible double claim with the reviewer's typed reason is sent with its facts and that reason, and without the automatic sentence" do
    id = other_program_record
    ship = approved_ship
    ship.update_columns(approval_overrides: { "double_claim" => "Scraps v2 paid only the art; this ship is the code" })

    assert_equal 1, unified_run[:pushed]

    text = @fake.rows.sole[:fields][F[:duplicate_justification]]
    assert_includes text, "Scraps v2 (approved 11/25/2026, 5.3 hours, same playable link)"
    assert_includes text, "Reviewer's reason for approving: Scraps v2 paid only the art; this ship is the code."
    assert_not_includes text, "is not claimed again"
    assert_not_includes text, id
  end

  test "an older record and a possible double claim together: both are named, the reviewer's reason follows, and no sentence says the earlier time is not claimed again" do
    other_program_record(approved: "2026-11-19", name: "Older")
    other_program_record(approved: "2026-11-26", name: "Newer", hours: 2)
    ship = approved_ship
    ship.update_columns(approval_overrides: { "double_claim" => "Different hours, checked" })

    assert_equal 1, unified_run[:pushed]

    text = @fake.rows.sole[:fields][F[:duplicate_justification]]
    assert_includes text, "Older (approved 11/19/2026, 5.3 hours)"
    assert_includes text, "Newer (approved 11/26/2026, 2 hours, same playable link)"
    assert_includes text, "Reviewer's reason for approving: Different hours, checked."
    assert_not_includes text, "not claimed again"
  end

  test "an older record with the same playable link (approved before the window) gets the automatic sentence, and the row is sent" do
    other_program_record(approved: "2026-11-19", name: "Older")
    approved_ship

    assert_equal 1, unified_run[:pushed]

    text = @fake.rows.sole[:fields][F[:duplicate_justification]]
    assert_includes text, "This playable link is already in the Unified YSWS DB: Older (approved 11/19/2026, 5.3 hours)."
    assert_includes text, "so time those records counted before then is not claimed again"
  end

  test "the same code URL and an older record keeps today's wording, and a record of Battletown's own program is never a double claim" do
    other_program_record(approved: "2026-10-31", name: "Older", code: "https://github.com/octo/space-farm", playable: nil)
    @unified.seed(L[:code_url] => "https://github.com/octo/space-farm", L[:program] => [ @lookup_config.program_record_id ], L[:program_name] => "Battletown", L[:approved_at] => "2026-11-25",
                  L[:hours] => 2, L[:email] => "pat.example@example.com")
    approved_ship

    assert_equal 1, unified_run[:pushed]
    text = @fake.rows.sole[:fields][F[:duplicate_justification]]
    assert_includes text, "This code URL is already in the Unified YSWS DB: Older (approved 10/31/2026, 5.3 hours)."
    assert_not_includes text, "Battletown (approved"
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
    blank = @config.with(fields: SUBMISSION_FIELDS.except(:code_url))

    log = capture_log { @result = UnifiedYsws::Push.run(config: blank, lookup_config: @lookup_config, now: NOW) }

    assert_equal [ 1, 1 ], [ @result[:idle], @result[:halted] ]
    assert_equal 1, log.scan("not_configured").size
    assert_empty @fake.requests + @unified.requests
    assert_empty @hca.requests_for("GET", "/api/v1/me")
    assert_equal [ "pending", 0 ], [ push_of(ship).status, push_of(ship).attempts ]
    with_submission_config(blank) { assert_equal :not_configured, UnifiedYsws::Push.health.reason }
    with_submission_config(blank_submission_config) { assert_equal :not_configured, UnifiedYsws::Push.health.reason }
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

  # --- held until the player is verified and YSWS eligible ---

  test "an unverified or ineligible player's approved ship is held: nothing is read or sent, and it waits daily" do
    unverified = unified_player.tap { |user| user.update_columns(verification_status: "needs_submission") }
    ineligible = unified_player.tap { |user| user.update_columns(ysws_eligible: false) }
    first = approved_ship(unverified)
    second = approved_ship(ineligible)

    assert_equal 2, unified_run[:awaiting_eligibility]

    assert_equal [ "awaiting_eligibility", "not_verified", NOW + 24.hours ], [ push_of(first).status, push_of(first).last_error_code, push_of(first).next_attempt_at ]
    assert_equal %w[awaiting_eligibility not_eligible], [ push_of(second).status, push_of(second).last_error_code ]
    assert_empty @fake.requests + @unified.requests
    assert_empty @hca.requests_for("GET", "/api/v1/me")
  end

  test "a held ship goes out by itself once the player becomes verified and eligible" do
    user = unified_player
    HcaCredential.where(user_id: user.id).update_all(expires_at: NOW + 10.days)
    user.update_columns(verification_status: "pending", ysws_eligible: false)
    ship = approved_ship(user)
    unified_run
    assert_equal "awaiting_eligibility", push_of(ship).status

    user.update_columns(verification_status: "verified") # verified, still not eligible: stays held
    later_run(NOW + 25.hours)
    assert_equal %w[awaiting_eligibility not_eligible], [ push_of(ship).status, push_of(ship).last_error_code ]

    user.update_columns(ysws_eligible: true)
    later_run(NOW + 50.hours)
    assert_equal "pushed", push_of(ship).status
    assert_nil push_of(ship).awaiting_since
  end

  test "becoming eligible makes the held ships due at once" do
    user = unified_player
    user.update_columns(ysws_eligible: false)
    ship = approved_ship(user)
    unified_run

    user.update!(ysws_eligible: true)

    assert_operator push_of(ship).next_attempt_at, :<=, Time.current
    assert_equal "awaiting_eligibility", push_of(ship).status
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
    # One clock for everything (the sign-in stamps Time.current, the runs take `now`): the pinned one, so the result never depends on the day.
    travel_to(NOW) do
      ship = approved_ship
      @hca.me = [ 200, { "identity" => IDENTITY.except("birthday") } ]

      unified_run
      assert_equal [ "awaiting_signin", "missing_birthday", NOW + 24.hours ], [ push_of(ship).status, push_of(ship).last_error_code, push_of(ship).next_attempt_at ]

      travel_to(NOW + 2.hours)
      @hca.me = [ 200, { "identity" => IDENTITY.deep_dup } ]
      UnifiedYsws::Push.signed_in(ship.user)
      assert_equal NOW + 2.hours, push_of(ship).next_attempt_at, "due at the sign-in, not a day later"
      assert_enqueued_jobs 1, only: UnifiedYsws::PushJob

      calls = @hca.requests_for("GET", "/api/v1/me").size
      later_run(NOW + 2.hours + 1.second)
      assert_equal calls + 1, @hca.requests_for("GET", "/api/v1/me").size, "Hack Club Auth was asked again (the token is still valid)"
      assert_equal [ "pushed", nil ], [ push_of(ship).status, push_of(ship).awaiting_since ]
      assert_equal 1, @fake.rows.size
    end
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
    @unified.on_post { [ 422, { "error" => { "type" => "INVALID_FILTER_BY_FORMULA", "message" => "bad formula" } } ] }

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
    @unified.on_post { [ 429, { "error" => "RATE_LIMIT_REACHED" }, { "Retry-After" => "7" } ] }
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
    ship = approved_ship(in_flight_at: NOW - 10.minutes, create_attempted_at: NOW - 10.minutes, attempts: 1)
    2.times { @fake.seed(F[:ship_id] => "ship-#{ship.id}") }

    assert_equal 1, unified_run[:needs_review]
    assert_equal %w[needs_review duplicate_rows], [ push_of(ship).status, push_of(ship).last_error_code ]
    assert_empty @fake.creates
  end

  test "another ship's row is never adopted: the key is exact" do
    other = approved_ship(queued: false)
    ship = approved_ship(in_flight_at: NOW - 10.minutes, create_attempted_at: NOW - 10.minutes, attempts: 1)
    @fake.seed(F[:ship_id] => "ship-#{other.id}")
    @fake.seed(F[:ship_id] => "ship-#{ship.id}0")

    unified_run

    assert_equal "pushed", push_of(ship).status
    assert_equal 3, @fake.rows.size, "a new row: neither near miss was taken"
  end

  test "with no Ship ID column: a lost create is found by the reference sentence in Additional Justification and adopted" do
    @config = @config.with(fields: SUBMISSION_FIELDS.except(:ship_id))
    ship = approved_ship
    landed_but_unanswered

    unified_run(client: slow_client)
    creates = @fake.creates.size
    later = later_run(NOW + 3.minutes)

    assert_equal [ 1, 0 ], [ later[:adopted], later[:pushed] ]
    assert_equal creates, @fake.creates.size, "nothing was created again"
    assert_equal %(FIND("ship-#{ship.id}-bt", {#{F[:justification_additional]}})), @fake.lookups.last.query["filterByFormula"]
    assert_equal [ "pushed", @fake.rows.sole[:id] ], push_of(ship).then { |row| [ row.status, row.airtable_record_id ] }
  end

  test "with no Ship ID column: no row found means create once; two rows go to a person; a near miss is not adopted" do
    @config = @config.with(fields: SUBMISSION_FIELDS.except(:ship_id))
    none = approved_ship(in_flight_at: NOW - 10.minutes, create_attempted_at: NOW - 10.minutes, attempts: 1)
    @fake.seed(F[:justification_additional] => "Battletown reference: ship-#{none.id}0-bt.")

    unified_run

    assert_equal "pushed", push_of(none).status
    assert_equal 2, @fake.rows.size, "created: ship-#{none.id}0-bt is a different ship"
    assert_equal 1, @fake.creates.size

    twice = approved_ship(in_flight_at: NOW - 10.minutes, create_attempted_at: NOW - 10.minutes, attempts: 1)
    2.times { @fake.seed(F[:justification_additional] => "Text.\nBattletown reference: ship-#{twice.id}-bt.") }

    assert_equal 1, unified_run[:needs_review]
    assert_equal %w[needs_review duplicate_rows], [ push_of(twice).status, push_of(twice).last_error_code ]
    assert_equal 1, @fake.creates.size
  end

  test "a lookup that keeps failing while a create may have landed sends the row to a person, never to a blind create" do
    ship = approved_ship(in_flight_at: NOW - 10.minutes, create_attempted_at: NOW - 10.minutes, attempts: @config.max_attempts - 1)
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

  test "an unclear create, then a person presses 'Try again': the exact lookup runs first and finds the row, so no second row is ever made" do
    ship = approved_ship(attempts: @config.max_attempts - 1)
    landed_but_unanswered

    unified_run(client: slow_client)
    push = push_of(ship)
    assert_equal [ "needs_review", "exhausted", 1 ], [ push.status, push.last_error_code, @fake.rows.size ]
    assert push.create_attempted_at, "the marker outlives the review"

    push.resolve_as_missing!(now: NOW + 1.hour)
    assert push.reload.create_attempted_at, "and the person's retry"
    creates = @fake.creates.size
    later_run(NOW + 2.hours)

    assert_equal creates, @fake.creates.size, "nothing created again"
    assert_equal %({#{F[:ship_id]}} = "ship-#{ship.id}"), @fake.lookups.last.query["filterByFormula"]
    assert_equal [ "pushed", @fake.rows.sole[:id] ], [ push.reload.status, push.airtable_record_id ]
  end

  test "a ship skipped or reviewed after an unclear create is still looked up first when tried again" do
    ship = approved_ship(status: "needs_review", last_error_code: "no_playable_url", create_attempted_at: NOW - 1.day)
    @fake.seed(F[:ship_id] => "ship-#{ship.id}")

    push_of(ship).resolve_as_missing!(now: NOW - 1.minute)
    unified_run

    assert_empty @fake.creates
    assert_equal [ "pushed", @fake.rows.sole[:id] ], [ push_of(ship).status, push_of(ship).airtable_record_id ]
  end

  test "a ship Airtable refuses on its own (422) goes to the back each time and to a person after 3 runs, while the others go through" do
    bad = approved_ship(repo: "https://github.com/octo/bad-one")
    good = Array.new(2) { |index| approved_ship(repo: "https://github.com/octo/good-#{index}", next_attempt_at: NOW + (index * 30).minutes) }
    refuse_bad = ->(request, fake) do
      if request.records.sole["fields"][F[:code_url]].include?("bad-one")
        [ 422, { "error" => { "type" => "INVALID_VALUE_FOR_COLUMN" } } ]
      else
        ids = fake.store(request)
        [ 200, { "records" => ids.map { |id| { "id" => id, "fields" => {} } } } ]
      end
    end
    20.times { @fake.on_post(&refuse_bad) }

    first = unified_run
    assert_equal [ 1, "pending", 1 ], [ first[:halted], push_of(bad).status, push_of(bad).refusals ]
    assert_operator push_of(bad).next_attempt_at, :>, NOW, "moved to the back"
    assert_equal :schema_drift, health.reason, "the banner shows every time"

    later_run(NOW + 15.minutes) # after the cooldown: the first good ship goes, then the bad one is refused again
    assert_equal [ "pushed", 2 ], [ push_of(good.first).status, push_of(bad).refusals ]
    later_run(NOW + 45.minutes)
    assert_equal [ "needs_review", "refused_422" ], [ push_of(bad).status, push_of(bad).last_error_code ]
    later_run(NOW + 60.minutes)
    assert_equal %w[pushed pushed], good.map { |ship| push_of(ship).status }

    post_retry = push_of(bad).tap { |push| push.resolve_as_missing!(now: NOW + 61.minutes) }
    assert_equal [ "pending", 0 ], [ post_retry.status, post_retry.refusals ], "a person's retry brings it back"
  end

  test "when every ship is refused (the table changed) nothing is set aside: every run halts and the banner stays" do
    ships = Array.new(3) { |index| approved_ship(repo: "https://github.com/octo/game-#{index}") }
    20.times { refuses(422, { "error" => { "type" => "UNKNOWN_FIELD_NAME" } }) }

    [ 0, 15, 35, 60, 90, 130 ].each { |minutes| assert_equal 1, later_run(NOW + minutes.minutes)[:halted] }

    assert(ships.all? { |ship| push_of(ship).status == "pending" }, "no ship was quarantined: nothing went through meanwhile")
    assert_equal :schema_drift, health.reason
    assert_empty @fake.rows
  end

  def simulate(user, date, seconds, key)
    HourEntry.create!(user: user, local_date: date, seconds: seconds, source: "adjustment", note: "Staff simulation: not real coding time",
                      created_by: StaffSimulation.created_by_for(user), idempotency_key: "sim-#{key}")
  end

  test "a ship whose window still holds simulated staff time (net, per date) is never sent: a person looks" do
    player = unified_player
    ship = approved_ship(player)
    simulate(player, ship.window_start_date, 600, "add-#{ship.id}")
    clean = approved_ship(repo: "https://github.com/octo/clean-one")

    unified_run

    assert_equal %w[needs_review simulated_time], [ push_of(ship).status, push_of(ship).last_error_code ]
    assert_equal "pushed", push_of(clean).status
    assert_equal 1, @fake.rows.size
  end

  test "simulated time that was fully reset (net zero: the reset writes negative rows, it deletes nothing) does not hold a real ship back" do
    player = unified_player
    ship = approved_ship(player)
    simulate(player, ship.window_start_date, 600, "add-#{ship.id}")
    simulate(player, ship.window_start_date, -600, "reset-#{ship.id}")
    assert StaffSimulation.entries(player).exists?, "the tagged rows are still there"

    unified_run

    assert_equal "pushed", push_of(ship).status
    assert_equal 1, @fake.rows.size
  end

  test "a partial reset that leaves one date with simulated time still holds the ship back" do
    player = unified_player
    ship = approved_ship(player)
    simulate(player, ship.window_start_date, 600, "add-a-#{ship.id}")
    simulate(player, ship.window_start_date, -600, "reset-a-#{ship.id}")
    simulate(player, ship.window_end_date, 900, "add-b-#{ship.id}")
    simulate(player, ship.window_end_date, -300, "reset-b-#{ship.id}")

    unified_run

    assert_equal %w[needs_review simulated_time], [ push_of(ship).status, push_of(ship).last_error_code ]
    assert_empty @fake.rows
  end

  # --- create only ---

  test "only GET and POST on the submission path and only the read-only search on the Unified path: never PATCH, PUT or DELETE, never a write to Unified" do
    approved_ship
    approved_ship(repo: "https://github.com/octo/moon-base", attempts: 1, in_flight_at: NOW - 10.minutes, create_attempted_at: NOW - 10.minutes)
    refuses(503)

    unified_run
    calls = @hca.requests_for("GET", "/api/v1/me").size
    later_run(NOW + 3.hours) # inside the test token's validity (NOW + 1 day), so every branch up to the create runs again

    assert_operator @hca.requests_for("GET", "/api/v1/me").size, :>, calls, "Hack Club Auth was consulted again"
    assert_equal %w[GET POST], @fake.requests.map(&:verb).uniq.sort
    assert_equal %w[POST], @unified.requests.map(&:verb).uniq, "only the search"
    assert_equal [ @unified.search_path ], @unified.requests.map(&:path).uniq
    assert_raises(ArgumentError) { Airtable::Client.new(config: @lookup_config, pacer: @pacer).create_records([ { L[:code_url] => "x" } ]) }
    assert_equal [ :update_records ], Airtable::Client.public_instance_methods(false).grep(/update|delete|upsert|patch|put|destroy/), "the one update is for NPS rows"
    [ @config, @lookup_config ].each do |config|
      assert_raises(ArgumentError) { Airtable::Client.new(config: config, pacer: @pacer).update_records("rec#{'A' * 14}" => { L[:code_url] => "x" }) }
    end
  end

  # --- pacing, the lock, the cap, the logs ---

  test "requests are at least min_interval apart under the real pacer, and the Unified base never sees more than 5 a second with the NPS push" do
    3.times { |index| approved_ship(repo: "https://github.com/octo/game-#{index}") }
    now = 10.0
    waits = []
    shipped = Airtable::UnifiedLookupConfig.current
    pacer = Airtable::Pacer.new(shipped.min_interval, clock: -> { now }, sleeper: ->(seconds) { waits << seconds.round(3); now += seconds })

    unified_run(client: Airtable::Client.new(config: @config, pacer: pacer), lookup_client: Airtable::Client.new(config: @lookup_config, pacer: pacer))

    assert_equal 6, @fake.requests.size + @unified.requests.size
    assert_equal [ shipped.min_interval ] * 5, waits
    # The base both pushes reach is the Unified YSWS Projects DB: the NPS rows are created there and the ship push reads it (the duplicate lookup).
    # Their two paces together must stay within Airtable's 5 requests a second per base; this fails if either interval is lowered.
    nps = Airtable::Config.current
    assert_equal nps.base_id, shipped.base_id
    assert_operator (1 / shipped.min_interval) + (1 / nps.min_interval), :<=, 5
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
      calls = @hca.requests_for("GET", "/api/v1/me").size
      later_run(NOW + 3.hours) # inside the token's validity: Hack Club Auth answers, with no address
      assert_operator @hca.requests_for("GET", "/api/v1/me").size, :>, calls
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

  test "the rake tasks: the backfill prints counts only; a push with a blank config is a failed, recorded run" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("unified:push")
    approved_ship(queued: false)

    out, = capture_io { Rake::Task["unified:backfill"].tap(&:reenable).invoke }
    assert_equal "unified:backfill dry run (APPLY=1 to write) to_create=1 created=0 excluded_staff_and_test=0\n", out

    exited = nil
    out, = with_submission_config(blank_submission_config) do
      capture_io do
        Rake::Task["unified:push"].tap(&:reenable).invoke
      rescue SystemExit => error
        exited = error
      end
    end
    assert_includes out, "unified:push"
    assert_equal 1, exited.status, "a blank config is a halted run, so the monitor goes red"
    assert_equal [ "failed", 1, 1 ], JobRun.find_by!(name: "unified:push").then { |run| [ run.status, run.counts["idle"], run.counts["halted"] ] }

    out, = capture_io { Rake::Task["unified:retry_failed"].tap(&:reenable).invoke }
    assert_equal "unified:retry_failed requeued=0\n", out
  end

  test "counts and health are what the admin page reads" do
    approved_ship(in_flight_at: NOW)
    approved_ship(status: "failed", last_error_code: "exhausted")
    approved_ship(status: "awaiting_signin", awaiting_since: NOW, last_error_code: "no_credential")

    assert_equal({ pending: 1, awaiting_signin: 1, awaiting_eligibility: 0, pushed: 0, failed: 1, skipped: 0, needs_review: 0, in_flight: 1 }, UnifiedYsws::Push.counts)
  end
end
