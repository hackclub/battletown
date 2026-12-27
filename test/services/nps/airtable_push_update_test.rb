require "test_helper"
require_relative "../../support/airtable_stub_helper"

# Updating the one Airtable row of a person's day when they add to their entry, against a loopback stand-in: the update carries the latest
# values once, a change before the create needs no update, a row settled by hand is found by its marker, and nothing else is ever sent.
# Never the real Airtable.
class Nps::AirtablePushUpdateTest < ActiveSupport::TestCase
  include AirtableStubHelper

  setup do
    Flipper.enable(:nps)
    Flipper.enable(:nps_airtable)
  end

  # Someone who can answer (onboarded, measured), so Nps::Feedback records what they send.
  def player = User.create!(hca_uid: "ident!update#{SecureRandom.hex(4)}", email: "player#{SecureRandom.hex(3)}@example.com", onboarded_at: NOW - 30.days)

  # An entry whose row was created in Airtable an hour ago (the row is in the stand-in, with its marker).
  def sent_answer(user = player, **options)
    push = queued_answer(user, **options)
    push_run
    assert_equal "sent", push.reload.status
    @fake.requests.clear
    push
  end

  # The person writes more on the /feedback page, the same day.
  # (A score is needed on every send; unless a test says otherwise it is the one the entry already has.)
  def add(push, now: NOW, score: nil, **answer)
    Nps::Feedback.call(user: push.nps_response.user, now: now, score: score || push.nps_response.score.to_s, **answer).tap { |result| assert result.updated? }
  end

  def stored(push) = @fake.rows.find { |row| row[:id] == push.reload.airtable_record_id }[:fields]

  def field(name) = @config.field(name)

  # --- the update ---

  test "an entry that changes after its row was created updates that row once, by its id, with only the answer's latest fields" do
    push = sent_answer(doing_well: "The boss fights are fun.", improve: "More shop items.")
    add(push, score: "4", improve: "Faster pages.")
    assert_equal NOW, push.reload.update_requested_at

    result = push_run(now: NOW + 1.minute)

    assert_equal [ 1, 1, 0 ], result.values_at(:updated, :requests, :sent)
    request = @fake.updates.sole
    assert_equal [ "PATCH", @config.records_path ], [ request.verb, request.path ]
    assert_equal false, request.json["typecast"]
    record = request.records.sole
    assert_equal push.airtable_record_id, record["id"]
    assert_equal({ field(:score) => 4, field(:doing_well) => "The boss fights are fun.", field(:improve) => "More shop items. / Faster pages.",
                   field(:answered_at) => NOW.utc.iso8601(3) }, record["fields"])
    assert_equal [ 4, "More shop items. / Faster pages.", [ @config.program_record_id ] ], stored(push).values_at(field(:score), field(:improve), field(:program))
    assert_equal [ nil, NOW + 1.minute, "sent", 1 ], [ push.reload.update_requested_at, push.synced_at, push.status, @fake.rows.size ]

    assert_equal 0, push_run(now: NOW + 2.minutes)[:requests], "sent once: nothing more to send"
    assert_empty @fake.creates
  end

  test "a change while the create is still waiting needs no update: the create carries the latest values" do
    push = queued_answer(player, score: 9, improve: "More shop items.")
    add(push, improve: "And a map.")
    assert_nil push.reload.update_requested_at

    result = push_run(now: NOW + 1.minute)

    assert_equal [ 1, 0 ], result.values_at(:sent, :updated)
    assert_equal "More shop items. / And a map.", @fake.creates.sole.records.sole["fields"][field(:improve)]
    assert_empty @fake.updates
  end

  test "a change while the create is on its way asks for an update, which follows the create in the same run" do
    push = queued_answer(player, score: 9, improve: "More shop items.")
    push.update_columns(in_flight_at: NOW - 1.second) # claimed: the create left with the old values
    add(push, score: "6", improve: "Faster pages.")
    assert_equal NOW, push.reload.update_requested_at

    # The create lands (the stand-in stores it with the old values) and the run that hears about it then sends the update.
    id = @fake.seed(field(:score) => 9, field(:marker) => "battletown,#{push.marker(@config)}")
    push.update_columns(status: "sent", airtable_record_id: id, sent_at: NOW, in_flight_at: nil)
    push_run(now: NOW + 1.minute)

    assert_equal 6, @fake.updates.sole.records.sole["fields"][field(:score)]
    assert_equal 6, stored(push)[field(:score)]
    assert_nil push.reload.update_requested_at
  end

  test "creates go before updates, and many updates go ten to a request" do
    pushes = Array.new(12) { sent_answer }
    waiting = queued_answer(player)
    pushes.each { |push| add(push, improve: "Later thought.") }

    result = push_run(now: NOW + 1.minute)

    assert_equal [ 1, 12, 3 ], result.values_at(:sent, :updated, :requests)
    assert_equal %w[POST PATCH PATCH], @fake.requests.map(&:verb)
    assert_equal [ 10, 2 ], @fake.updates.map { |request| request.records.size }
    assert_equal "sent", waiting.reload.status
  end

  test "an entry that changes again while its update is on the way keeps the request, and the next pass sends the newer values" do
    push = sent_answer
    add(push, improve: "First addition.")
    real = Nps::AirtableRow.method(:update_fields)
    calls = 0
    bump = lambda do |row, **options|
      fields = real.call(row, **options)
      if (calls += 1) == 1 # another answer committed just after the run read this one
        push.nps_response.update_columns(improve: "More shop items. / First addition. / Second addition.")
        NpsAirtablePush.where(id: row.id).update_all(update_requested_at: NOW + 30.seconds)
      end
      fields
    end

    stub_method(Nps::AirtableRow, :update_fields, bump) { push_run(now: NOW + 1.minute) }

    assert_equal [ "More shop items. / First addition.", "More shop items. / First addition. / Second addition." ],
                 @fake.updates.map { |request| request.records.sole["fields"][field(:improve)] }, "the request stayed, so a second pass sent the newer values"
    assert_equal [ nil, NOW + 1.minute ], [ push.reload.update_requested_at, push.synced_at ]
    assert_equal "More shop items. / First addition. / Second addition.", stored(push)[field(:improve)]
    assert_equal 0, push_run(now: NOW + 2.minutes)[:requests]
  end

  test "an update never empties a field: a box the prune has emptied is left out" do
    push = sent_answer(score: 8, doing_well: nil, improve: "More shop items.")
    add(push, improve: "And a map.")
    push.nps_response.update_columns(improve: nil)

    push_run(now: NOW + 1.minute)
    assert_equal [ field(:answered_at), field(:score) ].sort, @fake.updates.sole.records.sole["fields"].keys.sort
  end

  # --- rows settled by hand, and rows that are not there ---

  test "a row a person settled by hand (no record id) is found by its marker first, then updated" do
    push = queued_answer(player)
    id = @fake.seed(field(:score) => 9, field(:marker) => "battletown,#{push.marker(@config)}")
    push.update!(status: "needs_review", last_error_code: "ambiguous_no_lookup")
    push.resolve_as_sent!(now: NOW)
    add(push, improve: "Another thing.")

    result = push_run(now: NOW + 1.minute)

    assert_equal [ 2, 1 ], result.values_at(:requests, :updated)
    assert_equal %w[GET PATCH], @fake.requests.map(&:verb)
    assert_equal id, push.reload.airtable_record_id
    assert_equal id, @fake.updates.sole.records.sole["id"]
    assert_equal "More shop items. / Another thing.", stored(push)[field(:improve)]
    assert_nil push.update_requested_at
  end

  test "a row settled by hand that cannot be found goes to a person; 'it is in Airtable' drops the update, 'it is not' creates it once with the latest" do
    push = queued_answer(player)
    push.update!(status: "needs_review", last_error_code: "ambiguous_no_lookup")
    push.resolve_as_sent!(now: NOW)
    add(push, improve: "Another thing.")

    push_run(now: NOW + 1.minute)
    assert_equal [ "needs_review", "update_row_missing" ], [ push.reload.status, push.last_error_code ]
    assert_equal %w[GET], @fake.requests.map(&:verb)

    push.resolve_as_sent!(now: NOW + 2.minutes)
    assert_equal [ "sent", nil ], [ push.reload.status, push.update_requested_at ]
    assert_equal 0, push_run(now: NOW + 3.minutes)[:requests]

    push.update!(status: "needs_review", last_error_code: "update_row_missing", update_requested_at: NOW)
    push.resolve_as_missing!(now: NOW + 4.minutes)
    push_run(now: NOW + 5.minutes)
    assert_equal "More shop items. / Another thing.", @fake.creates.sole.records.sole["fields"][field(:improve)]
    assert_equal [ "sent", nil ], [ push.reload.status, push.update_requested_at ]
    assert_empty @fake.updates
  end

  # A sent row with no record id must never become `failed`: retry_failed would put it back as a create, and a second row would follow.
  test "a row settled by hand whose lookup Airtable refuses goes to a person, never to failed, and a retry creates nothing" do
    push = queued_answer(player)
    @fake.seed(field(:score) => 9, field(:marker) => "battletown,#{push.marker(@config)}")
    push.update!(status: "needs_review", last_error_code: "ambiguous_no_lookup")
    push.resolve_as_sent!(now: NOW)
    add(push, improve: "Another thing.")
    @fake.on_get { |_request, _fake| [ 422, { "error" => { "type" => "INVALID_FILTER_BY_FORMULA" } } ] }

    result = push_run(now: NOW + 1.minute)

    assert_equal [ 1, 0, 0 ], result.values_at(:needs_review, :failed, :updated)
    assert_equal [ "needs_review", "update_no_lookup", nil ], [ push.reload.status, push.last_error_code, push.airtable_record_id ]
    assert_equal 0, Nps::AirtablePush.retry_failed(now: NOW + 2.minutes), "nothing failed, so nothing goes back as a create"
    push_run(now: NOW + 3.minutes)
    assert_empty @fake.creates
    assert_equal 1, @fake.rows.size, "still one row for the entry"
  end

  test "a row settled by hand whose lookup times out is looked up again after a backoff, then updated" do
    push = queued_answer(player)
    id = @fake.seed(field(:score) => 9, field(:marker) => "battletown,#{push.marker(@config)}")
    push.update!(status: "needs_review", last_error_code: "ambiguous_no_lookup")
    push.resolve_as_sent!(now: NOW)
    add(push, improve: "Another thing.")
    @fake.on_get { |_request, _fake| [ 503, {} ] }

    assert_equal 1, push_run(now: NOW + 1.minute)[:released]
    assert_equal [ "sent", 1, "server_error", nil ], [ push.reload.status, push.attempts, push.last_error_code, push.airtable_record_id ]

    assert_equal 1, push_run(now: NOW + 4.minutes)[:updated]
    assert_equal [ id, nil ], [ push.reload.airtable_record_id, push.update_requested_at ]
    assert_empty @fake.creates
  end

  test "an update asked for while the create was out starts with a fresh count of attempts once the create lands" do
    push = queued_answer(player, score: 9)
    push.update_columns(attempts: @config.max_attempts - 1) # the create needed many tries
    @fake.on_post do |request, fake|
      push.reload.entry_changed!(now: NOW) # the person adds to the entry while the create is out
      fake.send(:create, request)
    end
    @fake.on_patch { |_request, _fake| [ 503, {} ] }

    push_run

    assert_equal %w[POST PATCH], @fake.requests.map(&:verb), "the create, then the update in the same run"
    assert_equal [ "sent", 1, "server_error", NOW ], [ push.reload.status, push.attempts, push.last_error_code, push.update_requested_at ],
                 "one timeout is one attempt of the update's own count, not the end of the create's"
  end

  test "the row's answered_at is the latest answer: text added later moves it there, not the entry's answered_at" do
    push = sent_answer(score: 9)
    scored_at = push.nps_response.answered_at
    # Words from a stale Orpheus form, after the score: kept in the entry, its score and its time left alone.
    assert Nps::Submit.call(user: push.nps_response.user, score: 5, source: "orpheus", window_date: Date.new(2026, 12, 1), now: NOW + 2.hours, improve: "Later thought.").already?
    push_run(now: NOW + 3.hours)
    assert_equal (NOW + 2.hours).utc.iso8601(3), @fake.updates.sole.records.sole["fields"][field(:answered_at)]
    assert_equal scored_at, push.nps_response.reload.answered_at, "the score's time stays"
  end

  test "with no marker field a row with no record id cannot be looked up: a person, and no request" do
    push = queued_answer(player)
    push.update!(status: "needs_review", last_error_code: "ambiguous_no_lookup")
    push.resolve_as_sent!(now: NOW)
    add(push, improve: "Another thing.")
    no_marker = @config.with(fields: @config.fields.except(:marker))

    push_run(config: no_marker, client: Airtable::Client.new(config: no_marker, pacer: @pacer), now: NOW + 1.minute)
    assert_equal [ "needs_review", "update_no_lookup" ], [ push.reload.status, push.last_error_code ]
    assert_empty @fake.requests
  end

  test "a row that is no longer in the table (deleted by hand) goes to a person as row_missing; the others in its batch are updated" do
    gone = sent_answer
    kept = sent_answer
    @fake.rows.reject! { |row| row[:id] == gone.airtable_record_id }
    [ gone, kept ].each { |push| add(push, improve: "Later thought.") }

    result = push_run(now: NOW + 1.minute)

    assert_equal [ 1, 1 ], result.values_at(:updated, :needs_review)
    assert_equal [ "needs_review", "row_missing" ], [ gone.reload.status, gone.last_error_code ]
    assert_equal [ "sent", nil ], [ kept.reload.status, kept.update_requested_at ]
    assert_equal [ 2, 1, 1 ], @fake.updates.map { |request| request.records.size }

    gone.resolve_as_sent!(now: NOW + 2.minutes)
    assert_equal [ "sent", nil, nil ], [ gone.reload.status, gone.update_requested_at, gone.airtable_record_id ], "the update that found nothing is dropped"
  end

  # --- failures ---

  test "an update that may or may not have landed is simply sent again after a backoff (it is safe twice), with no lookup" do
    push = sent_answer
    add(push, score: "3", improve: "Faster pages.")
    @fake.on_patch { |_request, _fake| [ 503, {} ] }

    result = push_run(now: NOW + 1.minute)
    assert_equal [ 0, 1 ], result.values_at(:updated, :released)
    assert_equal [ "sent", 1, NOW + 3.minutes, "server_error", NOW ], [ push.reload.status, push.attempts, push.next_attempt_at, push.last_error_code, push.update_requested_at ]
    assert_equal 0, push_run(now: NOW + 2.minutes)[:requests], "waits out the backoff"

    assert_equal 1, push_run(now: NOW + 4.minutes)[:updated]
    assert_equal %w[PATCH PATCH], @fake.requests.map(&:verb)
    assert_equal [ 0, nil, nil ], [ push.reload.attempts, push.last_error_code, push.update_requested_at ]
    assert_equal 3, stored(push)[field(:score)]
    assert_empty @fake.creates, "never a second row"
  end

  test "an update that keeps failing is failed with its record id, and a retry sends the update again, never a second create" do
    push = sent_answer
    add(push, score: "3", improve: "Faster pages.")
    push.update_columns(attempts: @config.max_attempts - 1)
    @fake.on_patch { |_request, _fake| :drop }

    push_run(now: NOW + 1.minute)
    assert_equal [ "failed", "exhausted" ], [ push.reload.status, push.last_error_code ]
    assert push.airtable_record_id

    assert_equal 1, Nps::AirtablePush.retry_failed(now: NOW + 2.minutes)
    assert_equal "sent", push.reload.status
    assert_equal 1, push_run(now: NOW + 2.minutes)[:updated]
    assert_empty @fake.creates
  end

  test "a refused update (a bad value) fails that one entry, keeps its record id, and leaves the row as it was" do
    push = sent_answer
    add(push, improve: "Later thought.")
    @fake.on_patch { |_request, _fake| [ 422, { "error" => { "type" => "INVALID_VALUE_FOR_COLUMN" } } ] }

    assert_equal 1, push_run(now: NOW + 1.minute)[:failed]
    assert_equal [ "failed", "invalid_value", 1 ], [ push.reload.status, push.last_error_code, push.attempts ]
    assert_equal "More shop items.", stored(push)[field(:improve)]
  end

  test "a rate-limited update waits, an unknown field halts as schema_drift, and a bad token halts: the request is kept each time" do
    push = sent_answer
    add(push, improve: "Later thought.")

    @fake.on_patch { |_request, _fake| [ 429, {}, { "Retry-After" => "9" } ] }
    push_run(now: NOW + 1.minute)
    assert_equal [ NOW + 1.minute + 9.seconds, "rate_limited", NOW ], [ push.reload.next_attempt_at, push.last_error_code, push.update_requested_at ]

    @fake.on_patch { |_request, _fake| [ 422, { "error" => { "type" => "UNKNOWN_FIELD_NAME" } } ] }
    assert_equal 1, push_run(now: NOW + 2.minutes)[:halted]
    assert_equal :schema_drift, Nps::AirtablePush.health.reason
    Nps::AirtablePush.clear_halt

    @fake.on_patch { |_request, _fake| [ 401, {} ] }
    assert_equal 1, push_run(now: NOW + 3.minutes)[:halted]
    assert_equal [ "sent", NOW ], [ push.reload.status, push.update_requested_at ]

    assert_equal 1, push_run(now: NOW + 4.minutes)[:updated]
  end

  # --- what never causes an update ---

  test "the prune empties the text without asking Airtable for anything" do
    push = sent_answer
    Nps::Prune.call(now: NOW + 91.days)
    assert_nil push.nps_response.reload.improve
    assert_nil push.reload.update_requested_at
    assert_equal 0, push_run(now: NOW + 91.days)[:requests]
  end

  test "an outbox row that is waiting or refused before any create is not marked for an update" do
    waiting = queued_answer(player)
    refused = queued_answer(player, status: "failed", last_error_code: "invalid_value")
    [ waiting, refused ].each { |push| add(push, improve: "More.") }
    assert_equal [ nil, nil ], [ waiting.reload.update_requested_at, refused.reload.update_requested_at ]
  end

  test "people who are not measured have no outbox row, so their feedback never reaches Airtable" do
    ghost = User.create!(hca_uid: "sim!update", onboarded_at: NOW - 30.days)
    assert Nps::Feedback.call(user: ghost, improve: "Words.", now: NOW).not_recorded?
    assert_equal 0, NpsAirtablePush.count - NpsAirtablePush.joins(nps_response: :user).merge(User.analytics_included).count
    assert_empty @fake.requests
  end
end
