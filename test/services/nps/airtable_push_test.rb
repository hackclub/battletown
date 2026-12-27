require "test_helper"
require "rake"
require_relative "../../support/airtable_stub_helper"

# The push to Airtable against a loopback stand-in: every way it can succeed or fail, and that it never creates a second row. Never the
# real Airtable.
class Nps::AirtablePushTest < ActiveSupport::TestCase
  include AirtableStubHelper

  setup do
    Flipper.enable(:nps)
    Flipper.enable(:nps_airtable)
  end

  def slow_client(read_timeout: 0.3) = Airtable::Client.new(config: @config.with(read_timeout: read_timeout), pacer: @pacer)

  def marker_of(push) = "battletown,bt-nps-#{push.push_key}"

  # The server stores the row, and then never answers.
  def landed_but_unanswered = @fake.on_post { |request, fake| fake.store(request) && :hang }

  # The server answers with this status and stores nothing.
  def refuses(status, body = { "error" => "SERVER" }, headers = {}) = @fake.on_post { |_request, _fake| [ status, body, headers ] }

  # --- success ---

  test "twelve waiting answers go in two requests of at most ten, and every row is sent with its record id" do
    pushes = Array.new(12) { queued_answer }

    result = push_run

    assert_equal [ 12, 2 ], [ result[:sent], result[:requests] ]
    assert_equal [ 10, 2 ], @fake.creates.map { |request| request.records.size }
    assert_equal({ "sent" => 12 }, NpsAirtablePush.group(:status).count)
    assert_equal @fake.rows.map { |row| row[:id] }, pushes.map { |push| push.reload.airtable_record_id }
    assert(pushes.all? { |push| push.sent_at == NOW && push.in_flight_at.nil? && push.attempts.zero? })
    assert_equal pushes.map { |push| marker_of(push) }, @fake.rows.map { |row| row[:fields][@config.field(:marker)] }
  end

  test "the request carries exactly the agreed fields, typecast off, and the email of the person" do
    push = queued_answer(score: 0, doing_well: nil)
    push_run

    request = @fake.creates.sole
    assert_equal false, request.json["typecast"]
    assert_equal [ 0, [ "rech8dLRbNGPINPAE" ], push.nps_response.user.email, "More shop items." ],
                 request.records.sole["fields"].values_at(*%w[fldWbHGO7UQUkYtYu fldzNjiMkRtN2V7Y0 fldylKfsw54T6Quvf fldcl0lviiqpaFfGZ])
    assert_equal %w[fldWbHGO7UQUkYtYu fldXSYurztepXkeCc fldcl0lviiqpaFfGZ fldfHBS1zukxXg9oK fldylKfsw54T6Quvf fldzNjiMkRtN2V7Y0].sort, request.records.sole["fields"].keys.sort
  end

  test "a sent row is never sent again, a failed one is not retried by itself, a needs_review one is left to a person" do
    sent = queued_answer(status: "sent", sent_at: NOW)
    failed = queued_answer(status: "failed", last_error_code: "invalid_value")
    review = queued_answer(status: "needs_review", last_error_code: "ambiguous_no_lookup", in_flight_at: NOW - 1.day)

    result = push_run

    assert_equal 0, result[:requests]
    assert_empty @fake.requests
    assert_equal %w[sent failed needs_review], [ sent, failed, review ].map { |push| push.reload.status }
  end

  test "a row that is not due yet waits" do
    queued_answer(next_attempt_at: NOW + 5.minutes)
    assert_equal 0, push_run[:requests]
  end

  # --- the switches ---

  test "with the nps_airtable flag off nothing is sent and waiting rows stay" do
    queued_answer
    without_feature(:nps_airtable) { assert_equal 1, push_run[:skipped] }
    assert_empty @fake.requests
    assert_equal({ "pending" => 1 }, NpsAirtablePush.group(:status).count)
  end

  test "with the nps flag off nothing is sent either" do
    queued_answer
    without_feature(:nps) { assert_equal 1, push_run[:skipped] }
    assert_empty @fake.requests
  end

  test "with no token the run does nothing, says so, and leaves every row pending" do
    queued_answer
    ENV.delete("AIRTABLE_TOKEN")
    log = capture_log { assert_nothing_raised { push_run(client: nil) } }

    assert_empty @fake.requests
    assert_equal({ "pending" => 1 }, NpsAirtablePush.group(:status).count)
    assert_equal :no_token, Nps::AirtablePush.health.reason
    assert_includes log, "nps.airtable skipped reason=no_token"
    assert_includes log, "nps.airtable halted reason=no_token"
  end

  test "the halt is logged at most once an hour, not every minute the cron comes round" do
    queued_answer
    ENV.delete("AIRTABLE_TOKEN")
    log = capture_log { 3.times { |minute| push_run(client: nil, now: NOW + minute.minutes) } }
    assert_equal 1, log.scan("halted reason=no_token").size

    assert_includes capture_log { push_run(client: nil, now: NOW + 61.minutes) }, "halted reason=no_token"
  end

  test "a halted run, and a run that stays quiet while a halt cools down, both report themselves as halted" do
    queued_answer
    refuses(404, {})
    assert_equal [ 1, 1 ], push_run.values_at(:halted, :requests)
    assert_equal [ 1, 0, 1 ], push_run(now: NOW + 1.minute).values_at(:halted, :requests, :skipped)
  end

  test "once the token is set the no_token halt is gone at once, not a day later" do
    queued_answer
    token = ENV.delete("AIRTABLE_TOKEN")
    push_run(client: nil)
    assert_equal :no_token, Nps::AirtablePush.health.reason

    ENV["AIRTABLE_TOKEN"] = token
    assert_nil Nps::AirtablePush.health, "the token check is live, so the remembered halt must not outlive the fix"
  end

  test "health is clear when all is well" do
    assert_nil Nps::AirtablePush.health
    without_feature(:nps_airtable) { ENV.delete("AIRTABLE_TOKEN"); assert_nil Nps::AirtablePush.health, "off is not broken" }
  end

  # --- rate limits and refusals ---

  test "429 with Retry-After releases the rows until then, counts no attempt, and ends the run" do
    pushes = Array.new(12) { queued_answer }
    refuses(429, { "error" => "RATE_LIMIT_REACHED" }, { "Retry-After" => "7" })

    result = push_run

    assert_equal [ 1, 10 ], [ result[:requests], result[:released] ]
    assert_equal 1, @fake.creates.size
    assert_equal [ NOW + 7.seconds ] * 10 + [ NOW - 1.minute ] * 2, pushes.map { |push| push.reload.next_attempt_at }
    assert(pushes.all? { |push| push.attempts.zero? && push.in_flight_at.nil? && push.status == "pending" })
    assert_equal "rate_limited", pushes.first.last_error_code
    assert_equal [ 1, 2 ], push_run(now: NOW + 3.seconds).values_at(:requests, :sent), "only the two that were never tried go before the wait is over"
    assert_equal [ 1, 10 ], push_run(now: NOW + 8.seconds).values_at(:requests, :sent)
  end

  test "429 without Retry-After waits thirty seconds" do
    push = queued_answer
    refuses(429, {})
    push_run
    assert_equal NOW + 30.seconds, push.reload.next_attempt_at
  end

  test "401 and 403 halt the run and leave the rows untouched" do
    [ 401, 403 ].each do |status|
      push = queued_answer
      refuses(status, { "error" => { "type" => "AUTHENTICATION_REQUIRED" } })

      result = push_run

      assert_equal [ 1, 1, 0 ], [ result[:requests], result[:halted], result[:sent] ], status
      assert_equal [ "pending", 0, nil, NOW - 1.minute ], [ push.reload.status, push.attempts, push.in_flight_at, push.next_attempt_at ]
      assert_equal :unauthorized, Nps::AirtablePush.health.reason
    end
  end

  test "once the token works again the next run sends and the halt clears" do
    queued_answer
    refuses(401, {})
    push_run
    assert_equal :unauthorized, Nps::AirtablePush.health.reason

    assert_equal 1, push_run(now: NOW + 1.minute)[:sent]
    assert_nil Nps::AirtablePush.health
  end

  test "404 halts as not_found, and waits before asking again" do
    push = queued_answer
    refuses(404, { "error" => "NOT_FOUND" })

    assert_equal 1, push_run[:halted]
    assert_equal [ "pending", "not_found" ], [ push.reload.status, push.last_error_code ]
    assert_equal :not_found, Nps::AirtablePush.health.reason
    assert_equal 0, push_run(now: NOW + 2.minutes)[:requests], "quiet while it cools down"
    assert_equal 1, push_run(now: NOW + 11.minutes)[:requests]
  end

  test "an unknown field means the table changed: halt as schema_drift, keep every row pending, one request, no schema call" do
    drifted = @config.with(fields: @config.fields.merge(improve: "fldDriftedField12"))
    pushes = Array.new(3) { queued_answer }

    result = push_run(config: drifted, client: Airtable::Client.new(config: drifted, pacer: @pacer))

    assert_equal [ 1, 1, 0 ], [ result[:requests], result[:halted], result[:sent] ]
    assert_equal [ "pending" ], pushes.map { |push| push.reload.status }.uniq
    assert_equal [ "unknown_field" ], pushes.map(&:last_error_code).uniq
    assert_equal :schema_drift, Nps::AirtablePush.health.reason
    assert_equal 1, @fake.requests.size

    assert_equal 0, push_run(config: drifted, client: Airtable::Client.new(config: drifted, pacer: @pacer), now: NOW + 2.minutes)[:requests], "no retry storm"
    assert_equal 3, push_run(now: NOW + 3.minutes)[:sent], "a fixed config is picked up at once"
    assert_nil Nps::AirtablePush.health
  end

  test "one bad answer in a batch is found by trying them one by one: it fails with a code, the others are sent" do
    good = [ queued_answer(score: 8), queued_answer(score: 9) ]
    bad = queued_answer(score: 3)
    @fake.refuse_if = ->(fields) { fields[@config.field(:score)] == 3 }

    result = push_run

    assert_equal [ 2, 1 ], [ result[:sent], result[:failed] ]
    assert_equal [ "failed", "invalid_value", 1, nil ], [ bad.reload.status, bad.last_error_code, bad.attempts, bad.in_flight_at ]
    assert_equal %w[sent sent], good.map { |push| push.reload.status }
    assert_equal 1 + 3, @fake.creates.size
    assert_equal 2, @fake.rows.size
    assert_equal 0, push_run(now: NOW + 1.day)[:requests], "a failed row is not retried by itself"
  end

  test "retry_failed puts refused answers back, and only those" do
    failed = queued_answer(status: "failed", attempts: 1, last_error_code: "invalid_value")
    kept = queued_answer(status: "needs_review", last_error_code: "exhausted")

    assert_equal 1, Nps::AirtablePush.retry_failed(now: NOW)
    assert_equal [ "pending", 0, nil ], [ failed.reload.status, failed.attempts, failed.last_error_code ]
    assert_equal "needs_review", kept.reload.status
    assert_equal 1, push_run[:sent]
  end

  # --- ambiguous failures: never a second row ---

  test "a read timeout after the server stored the row: no create on the next try, the stored row is adopted by its marker" do
    push = queued_answer
    landed_but_unanswered

    result = push_run(client: slow_client)
    assert_equal [ 1, 0 ], [ result[:requests], result[:sent] ]
    assert_equal [ "pending", 1, NOW, NOW + 2.minutes, "timeout" ], [ push.reload.status, push.attempts, push.in_flight_at, push.next_attempt_at, push.last_error_code ]

    assert_equal 0, push_run(now: NOW + 1.minute)[:requests], "not due, and too soon to look"

    result = push_run(now: NOW + 3.minutes)
    assert_equal [ 1, 1 ], [ result[:adopted], result[:requests] ]
    assert_equal [ "sent", @fake.rows.sole[:id], nil ], [ push.reload.status, push.airtable_record_id, push.in_flight_at ]
    assert_equal 1, @fake.creates.size, "the second create never happened"
    assert_equal 1, @fake.rows.size
    assert_equal "GET", @fake.requests.last.verb
  end

  test "a read timeout where the row did not land: the lookup finds nothing and the row is created once" do
    push = queued_answer
    @fake.on_post { |_request, _fake| :hang }

    push_run(client: slow_client)
    assert_empty @fake.rows

    result = push_run(now: NOW + 3.minutes)
    assert_equal [ 1, 0, 1 ], [ result[:sent], result[:adopted], @fake.rows.size ]
    assert_equal [ "POST", "GET", "POST" ], @fake.requests.map(&:verb)
    assert_equal [ "sent", 0 ], [ push.reload.status, push.in_flight_at.to_i ]
    assert_equal 0, push.attempts, "created: a later update starts a fresh count"
  end

  test "the lookup waits for the settle time: a row in flight for under two minutes is not touched" do
    push = queued_answer(in_flight_at: NOW - 30.seconds, next_attempt_at: NOW - 1.minute)

    assert_equal 0, push_run[:requests]
    assert_equal NOW - 30.seconds, push.reload.in_flight_at
    assert_equal 2, push_run(now: NOW + 100.seconds)[:requests], "the lookup finds nothing, then the row is created once"
    assert_equal %w[GET POST], @fake.requests.map(&:verb)
  end

  test "a process that died mid-request leaves a row in flight, and the next run looks before it creates" do
    stored = queued_answer(in_flight_at: NOW - 10.minutes, next_attempt_at: NOW - 9.minutes)
    @fake.store(Struct.new(:records).new([ { "fields" => { @config.field(:marker) => marker_of(stored) } } ]))
    lost = queued_answer(in_flight_at: NOW - 10.minutes, next_attempt_at: NOW - 9.minutes)

    result = push_run

    assert_equal [ 1, 1 ], [ result[:adopted], result[:sent] ]
    assert_equal [ "sent", "sent" ], [ stored.reload.status, lost.reload.status ]
    assert_equal 1, @fake.creates.size, "only the row that was not there was created"
    assert_equal 2, @fake.rows.size
  end

  test "500, 502, 503 and 504 are ambiguous: the next try looks first and never creates blindly" do
    [ 500, 502, 503, 504 ].each do |status|
      push = queued_answer
      landed = status.even?
      @fake.on_post { |request, fake| fake.store(request) if landed; [ status, {} ] }
      before = @fake.rows.size

      push_run
      assert_equal [ "pending", NOW, "server_error" ], [ push.reload.status, push.in_flight_at, push.last_error_code ], status

      push_run(now: NOW + 3.minutes)
      assert_equal before + 1, @fake.rows.size, "status #{status}: exactly one row exists whether or not the first request landed"
      assert_equal "sent", push.reload.status
      NpsAirtablePush.where(id: push.id).delete_all
      @fake.requests.clear
    end
  end

  test "a lookup that fails sends the row to a person: no create, no more automatic attempts" do
    [ [ 500, {} ], [ 401, {} ], [ 403, {} ], [ 200, "not json" ] ].each do |status, body|
      push = queued_answer(in_flight_at: NOW - 10.minutes, next_attempt_at: NOW - 9.minutes)
      @fake.on_get { |_request, _fake| [ status, body ] }

      result = push_run
      assert_equal [ 1, 0 ], [ result[:needs_review], result[:sent] ], status
      assert_equal [ "needs_review", "ambiguous_no_lookup", nil ], [ push.reload.status, push.last_error_code, push.in_flight_at ]
      assert_empty @fake.creates

      @fake.requests.clear
      assert_equal 0, push_run(now: NOW + 1.day)[:requests], "a person decides now"
      NpsAirtablePush.where(id: push.id).delete_all
    end
  end

  test "a rate-limited lookup waits, it does not give up" do
    push = queued_answer(in_flight_at: NOW - 10.minutes, next_attempt_at: NOW - 9.minutes)
    @fake.on_get { |_request, _fake| [ 429, {}, { "Retry-After" => "20" } ] }

    push_run
    assert_equal [ "pending", NOW + 20.seconds ], [ push.reload.status, push.next_attempt_at ]
  end

  test "without a marker field an ambiguous failure goes straight to a person, and a definite one still retries" do
    unmarked = @config.with(fields: @config.fields.except(:marker))
    client = Airtable::Client.new(config: unmarked, pacer: @pacer)
    ambiguous = queued_answer
    landed_but_unanswered
    push_run(config: unmarked, client: Airtable::Client.new(config: unmarked.with(read_timeout: 0.3), pacer: @pacer))
    assert_equal [ "needs_review", "ambiguous_no_lookup" ], [ ambiguous.reload.status, ambiguous.last_error_code ]

    definite = queued_answer
    @fake.stop
    push_run(config: unmarked, client: client)
    assert_equal [ "pending", 1, "connection_failed" ], [ definite.reload.status, definite.attempts, definite.last_error_code ]
  end

  test "an unresolved ambiguous row that runs out of attempts needs review, it does not fail" do
    push = queued_answer(attempts: 7)
    landed_but_unanswered

    push_run(client: slow_client)

    assert_equal [ "needs_review", 8, "exhausted", nil ], [ push.reload.status, push.attempts, push.last_error_code, push.in_flight_at ]
  end

  # --- no connection: nothing was sent, so a plain retry is safe ---

  test "a refused connection backs the rows off with no lookup, and the next try creates them" do
    pushes = [ queued_answer, queued_answer ]
    @fake.stop

    result = push_run
    assert_equal [ 0, 1 ], [ result[:sent], result[:requests] ]
    assert_equal [ [ "pending", 1, nil, NOW + 2.minutes, "connection_failed" ] ],
                 pushes.map { |push| [ push.reload.status, push.attempts, push.in_flight_at, push.next_attempt_at, push.last_error_code ] }.uniq
    assert_equal 0, push_run(now: NOW + 1.minute)[:requests]
  end

  test "backoff doubles from two minutes up to the cap, and a definite failure that never ends is failed, not needs_review" do
    push = queued_answer(attempts: 5)
    @fake.stop
    push_run
    assert_equal [ 6, NOW + 60.minutes ], [ push.reload.attempts, push.next_attempt_at ], "2**6 minutes is capped at 60"

    push.update!(attempts: 7, next_attempt_at: NOW)
    push_run
    assert_equal [ "failed", "exhausted" ], [ push.reload.status, push.last_error_code ]
  end

  test "a submit is unaffected by Airtable being down: the answer is saved, the row queued, nothing sent" do
    @fake.stop
    user = users(:onboarded)

    result = Nps::Submit.call(user: user, score: 8, source: "orpheus", window_date: Date.new(2026, 11, 11), now: Time.utc(2026, 11, 12, 12),
                              doing_well: "Fun.", improve: nil)

    assert result.created?
    assert_equal "pending", result.response.airtable_push.status
    assert_enqueued_jobs 1, only: Nps::AirtablePushJob
  end

  test "a failure while queueing the push never touches the answer" do
    user = users(:onboarded)
    stub_method(NpsAirtablePush, :create_or_find_by!, ->(*) { raise ActiveRecord::StatementInvalid, "outbox down" }) do
      result = Nps::Submit.call(user: user, score: 8, source: "orpheus", window_date: Date.new(2026, 11, 11), now: Time.utc(2026, 11, 12, 12), improve: "More.")
      assert result.created?
    end
    assert_equal 1, NpsResponse.count
    assert_equal 0, NpsAirtablePush.count
  end

  # --- who is queued ---

  test "an answer is queued while the flag is on, for included people only, and not when it is off" do
    included = NpsResponse.create!(user: users(:onboarded), score: 9, source: "orpheus", answered_at: NOW, prompt_window_date: Date.new(2026, 12, 1))
    staff = User.create!(hca_uid: "sim!airtable-staff", email: "sim@example.com")
    simulated = NpsResponse.create!(user: staff, score: 9, source: "orpheus", answered_at: NOW, prompt_window_date: Date.new(2026, 12, 1))
    without_feature(:nps_airtable) do
      off = NpsResponse.create!(user: users(:new_user), score: 9, source: "orpheus", answered_at: NOW, prompt_window_date: Date.new(2026, 12, 1))
      assert_nil off.reload.airtable_push
    end

    assert_equal "pending", included.reload.airtable_push.status
    assert_nil simulated.reload.airtable_push, "simulated players are never pushed"
  end

  test "an entry with no score is never queued, and is queued when the same day's entry gets a score" do
    user = users(:onboarded)
    now = Time.utc(2026, 11, 12, 12)

    # An older entry of words only (such rows exist from before a score was needed on every send).
    older = NpsResponse.create!(user: user, source: "link", doing_well: "Fun.", answered_at: now, prompt_window_date: now.to_date, text_written_at: now)
    assert_nil older.reload.airtable_push, "words with no score are not sent to Unified (a blank score reads as a detractor there)"
    assert_equal 0, push_run(now: now)[:requests]

    scored = Nps::Submit.call(user: user, score: 9, source: "orpheus", window_date: Date.new(2026, 11, 11), now: now + 2.minutes, doing_well: nil, improve: "More shop items.")
    assert scored.updated?
    push = scored.response.reload.airtable_push
    assert_equal "pending", push.status, "the score queues the day's entry, with its text"

    NpsAirtablePush.update_all(next_attempt_at: NOW)
    push_run
    row = @fake.rows.sole[:fields]
    assert_equal [ 9, "Fun.", "More shop items." ], [ row[@config.field(:score)], row[@config.field(:doing_well)], row[@config.field(:improve)] ].map { |v| v.is_a?(String) ? v.delete("\\") : v }
  end

  test "changing an existing score does not queue a second row" do
    user = users(:onboarded)
    now = Time.utc(2026, 11, 12, 12)
    Nps::Submit.call(user: user, score: 9, source: "orpheus", window_date: Date.new(2026, 11, 11), now: now, doing_well: "Fun.", improve: nil)
    Nps::Feedback.call(user: user, score: 4, now: now + 1.minute, doing_well: nil, improve: "Slow.")

    assert_equal 1, NpsAirtablePush.count
  end

  # --- backfill ---

  test "the backfill is a dry run unless asked, skips staff and test players, and is safe to repeat" do
    without_feature(:nps_airtable) do
      NpsResponse.create!(user: users(:onboarded), score: 9, source: "orpheus", answered_at: NOW - 3.days, prompt_window_date: Date.new(2026, 11, 28), comment: "an old comment")
      NpsResponse.create!(user: users(:new_user), score: 4, source: "slack_dm", answered_at: NOW - 1.hour, prompt_window_date: Date.new(2026, 12, 1))
      NpsResponse.create!(user: User.create!(hca_uid: "sim!backfill", email: "s@example.com"), score: 5, source: "orpheus", answered_at: NOW, prompt_window_date: Date.new(2026, 12, 1))
      NpsResponse.create!(user: User.create!(hca_uid: "ident!feedbackonly", email: "fo@example.com"), score: nil, doing_well: "Feedback only.", source: "link", answered_at: NOW, prompt_window_date: Date.new(2026, 12, 1)) # no score: never queued
    end

    dry = Nps::AirtablePush.backfill
    assert_equal [ false, 2, 0, 1 ], [ dry.applied, dry.to_create, dry.created, dry.excluded ]
    assert_equal 0, NpsAirtablePush.count

    limited = Nps::AirtablePush.backfill(apply: true, since: NOW - 1.day)
    assert_equal [ 1, 1 ], [ limited.created, NpsAirtablePush.count ]

    applied = Nps::AirtablePush.backfill(apply: true)
    assert_equal [ true, 1, 2 ], [ applied.applied, applied.created, NpsAirtablePush.count ]
    assert_equal 0, Nps::AirtablePush.backfill(apply: true).created

    NpsAirtablePush.update_all(next_attempt_at: NOW)
    assert_equal 2, push_run[:sent]
    assert_not_includes @fake.rows.flat_map { |row| row[:fields].values }.map(&:to_s), "an old comment"
  end

  test "the rake tasks: the backfill prints counts only and changes nothing without APPLY, and the push runs recorded" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("nps:push_airtable")
    without_feature(:nps_airtable) { NpsResponse.create!(user: users(:onboarded), score: 9, source: "orpheus", answered_at: NOW, prompt_window_date: Date.new(2026, 12, 1)) }

    out, = capture_io { Rake::Task["nps:backfill_airtable"].tap(&:reenable).invoke }
    assert_equal "nps:backfill_airtable dry run (APPLY=1 to write) to_create=1 created=0 excluded_staff_and_test=0\n", out
    assert_equal 0, NpsAirtablePush.count

    ENV.delete("AIRTABLE_TOKEN")
    exited = nil
    out, = capture_io do
      Rake::Task["nps:push_airtable"].tap(&:reenable).invoke
    rescue SystemExit => error
      exited = error
    end
    assert_includes out, "nps:push_airtable"
    assert_equal 1, exited.status, "no token is a failed run, so the staleness monitor goes red"
    run = JobRun.find_by!(name: "nps:push_airtable")
    assert_equal [ "failed", 1, 1 ], [ run.status, run.counts["skipped"], run.counts["halted"] ]
  end

  # --- pacing, concurrency, mapping gaps, logs ---

  test "twenty-five rows go in three requests of at most ten, at least a quarter of a second apart" do
    Array.new(25) { queued_answer }
    now = 50.0
    waits = []
    pacer = Airtable::Pacer.new(0.25, clock: -> { now }, sleeper: ->(seconds) { waits << seconds; now += seconds })

    result = push_run(client: Airtable::Client.new(config: @config, pacer: pacer))

    assert_equal [ 25, 3 ], [ result[:sent], result[:requests] ]
    assert_equal [ 10, 10, 5 ], @fake.creates.map { |request| request.records.size }
    assert_equal [ 0.25, 0.25 ], waits
  end

  test "a run handles at most run_cap rows" do
    Array.new(25) { queued_answer }
    capped = @config.with(run_cap: 15)

    result = push_run(config: capped, client: Airtable::Client.new(config: capped, pacer: @pacer))

    assert_equal [ 15, 2 ], [ result[:sent], result[:requests] ]
    assert_equal [ 10, 5 ], @fake.creates.map { |request| request.records.size }
  end

  test "two runs never overlap: while one holds the lock, the other does nothing" do
    queued_answer
    # A second session: the test's own would share the lock. It reuses the first one's conninfo (host, port, login, password), because CI
    # reaches Postgres over TCP with a password, not a local socket.
    info = ActiveRecord::Base.connection.raw_connection.conninfo_hash.slice(:host, :hostaddr, :port, :user, :password, :dbname).compact
    other = PG.connect(info)
    other.exec("SELECT pg_advisory_lock(#{Nps::AirtablePush::LOCK_KEY})")

    assert_equal 1, push_run[:skipped]
    assert_empty @fake.requests
  ensure
    other&.close
  end

  test "a mapping gap leaves that key out of every row, sends the rest, and is named in the log" do
    gapped = @config.with(fields: @config.fields.except(:improve))
    queued_answer

    log = capture_log { push_run(config: gapped, client: Airtable::Client.new(config: gapped, pacer: @pacer)) }

    assert_not_includes @fake.creates.sole.records.sole["fields"].keys, @config.field(:improve)
    assert_equal 6, @fake.creates.sole.records.sole["fields"].size
    assert_includes log, "mapping_gap=improve"
  end

  test "the token and the people's words are in no log line, whatever fails" do
    queued_answer(doing_well: "SECRETWORDS about my school", improve: "MOREWORDS")
    log = capture_log do
      [ [ 429, {} ], [ 401, {} ], [ 404, {} ], [ 422, { "error" => { "type" => "UNKNOWN_FIELD_NAME" } } ], [ 500, {} ], [ 200, "junk" ] ].each_with_index do |(status, body), index|
        refuses(status, body)
        push_run(now: NOW + (index * 20).minutes)
      end
      landed_but_unanswered
      push_run(client: slow_client, now: NOW + 3.hours)
      @fake.stop
      push_run(now: NOW + 5.hours)
    end

    assert_not_includes log, FakeAirtable::TOKEN
    assert_not_includes log, "SECRETWORDS"
    assert_not_includes log, "MOREWORDS"
    assert_not_includes log, NpsAirtablePush.first.nps_response.user.email
  end

  test "counts and health are what the admin page reads: counts by status, the maybe-created ones and the updates waiting, no person" do
    queued_answer
    queued_answer(in_flight_at: NOW, status: "pending")
    queued_answer(status: "needs_review")

    queued_answer(status: "sent", update_requested_at: NOW)
    queued_answer(status: "sent")

    assert_equal({ pending: 2, sent: 2, failed: 0, needs_review: 1, in_flight: 1, updates: 1 }, Nps::AirtablePush.counts)
  end

  test "a clean run logs its counts without the word failed (Orchard files that as an error); a run with failures keeps it" do
    tally = ->(extra) { Nps::AirtablePush::TALLIES.index_with(0).merge(extra) }
    build = lambda do |counts|
      Nps::AirtablePush.allocate.tap do |push|
        push.instance_variable_set(:@config, Struct.new(:gaps).new([]))
        push.instance_variable_set(:@tally, tally.call(counts))
      end
    end
    log = capture_log { build.call(sent: 1).send(:log_run) }
    assert_includes log, "nps.airtable run sent=1"
    assert_no_match(/failed/, log)

    bad = build.call(sent: 1, failed: 2)
    assert_includes capture_log { bad.send(:log_run) }, "failed=2"
  end

  private

  def capture_log
    io = StringIO.new
    was = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = was
  end
end
