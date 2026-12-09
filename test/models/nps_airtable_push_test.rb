require "test_helper"
require_relative "../support/airtable_stub_helper"

class NpsAirtablePushTest < ActiveSupport::TestCase
  include AirtableStubHelper

  test "a new row is pending, due now, with a random key, and holds nothing about the person" do
    push = queued_answer
    fresh = NpsAirtablePush.create!(nps_response: queued_answer.nps_response.dup.tap { |copy| copy.prompt_window_date = Date.new(2026, 1, 1); copy.answered_on = Date.new(2026, 1, 1); copy.save! })

    assert_equal [ "pending", 0, nil, nil, nil ], [ fresh.status, fresh.attempts, fresh.in_flight_at, fresh.airtable_record_id, fresh.last_error_code ]
    assert_match(/\A[0-9a-f]{16}\z/, fresh.push_key)
    assert_not_equal push.push_key, fresh.push_key
    assert_equal "bt-nps-#{fresh.push_key}", fresh.marker(@config)
    assert_empty NpsAirtablePush.column_names & %w[email user_id comment doing_well improve score slack_id name]
  end

  test "one outbox row per answer, and only the known statuses and error codes" do
    push = queued_answer
    assert_raises(ActiveRecord::RecordNotUnique) { NpsAirtablePush.create!(nps_response: push.nps_response) }
    assert_not NpsAirtablePush.new(nps_response: push.nps_response, status: "sending").valid?
    assert_not NpsAirtablePush.new(nps_response: push.nps_response, last_error_code: "Airtable said: bad email player@example.com").valid?
    assert_not NpsAirtablePush.new(nps_response: push.nps_response, attempts: 11).valid?
  end

  test "the database holds the same lines" do
    push = queued_answer

    assert_raises(ActiveRecord::StatementInvalid) { push.update_columns(status: "sending") }
    assert_raises(ActiveRecord::StatementInvalid) { push.update_columns(last_error_code: "Not A Code") }
    assert_raises(ActiveRecord::StatementInvalid) { push.update_columns(attempts: 11) }
  end

  test "every error code the push can write is allowed" do
    codes = NpsAirtablePush::ERROR_CODES
    assert_empty %w[rate_limited unauthorized not_found unknown_field invalid_value invalid_request connection_failed connection_lost timeout server_error
                    bad_response unexpected_status ambiguous_no_lookup exhausted] - codes
    assert(codes.all? { |code| code.match?(Airtable::Error::CODE_FORMAT) })
  end

  test "it goes with the answer, and so with the person" do
    push = queued_answer
    push.nps_response.user.destroy!

    assert_not NpsAirtablePush.exists?(push.id)
  end

  test "counts by status, with zeros" do
    queued_answer
    queued_answer(status: "sent")

    assert_equal({ "pending" => 1, "sent" => 1, "failed" => 0, "needs_review" => 0 }, NpsAirtablePush.counts)
  end

  test "a person's two ways to settle a row that may or may not be in Airtable" do
    push = queued_answer(status: "needs_review", attempts: 8, in_flight_at: NOW, last_error_code: "exhausted")
    push.resolve_as_missing!(now: NOW)
    assert_equal [ "pending", 0, nil, nil, NOW ], [ push.status, push.attempts, push.in_flight_at, push.last_error_code, push.next_attempt_at ]

    other = queued_answer(status: "needs_review", last_error_code: "ambiguous_no_lookup")
    other.resolve_as_sent!(now: NOW)
    assert_equal [ "sent", NOW, nil ], [ other.status, other.sent_at, other.last_error_code ]
  end

  test "a change to the entry asks for an update only when Airtable's copy may be behind" do
    waiting = queued_answer
    waiting.entry_changed!(now: NOW)
    assert_nil waiting.update_requested_at, "the create is built at push time: it will carry the change"

    refused = queued_answer(status: "failed", last_error_code: "invalid_value")
    refused.entry_changed!(now: NOW)
    assert_nil refused.update_requested_at, "a refused create is created again with the latest values"

    on_its_way = queued_answer(in_flight_at: NOW - 1.second, attempts: 2)
    on_its_way.entry_changed!(now: NOW)
    assert_equal [ NOW, "pending", 2 ], [ on_its_way.update_requested_at, on_its_way.status, on_its_way.attempts ]

    sent = queued_answer(status: "sent", airtable_record_id: "rec#{'A' * 14}", attempts: 3, last_error_code: "timeout", next_attempt_at: NOW - 1.day)
    sent.entry_changed!(now: NOW)
    assert_equal [ NOW, 0, NOW, nil ], [ sent.update_requested_at, sent.attempts, sent.next_attempt_at, sent.last_error_code ], "a fresh request, a fresh count"
    sent.update!(attempts: 2, next_attempt_at: NOW + 8.minutes)
    sent.entry_changed!(now: NOW + 1.minute)
    assert_equal [ NOW + 1.minute, 2, NOW + 8.minutes ], [ sent.update_requested_at, sent.attempts, sent.next_attempt_at ], "a waiting update keeps its backoff"

    refused_update = queued_answer(status: "failed", airtable_record_id: "rec#{'B' * 14}", last_error_code: "invalid_value")
    refused_update.entry_changed!(now: NOW)
    assert_equal NOW, refused_update.update_requested_at
  end

  test "settling by hand: 'it is in Airtable' drops only an update that could not find the row; 'it is not' creates it once more, from scratch" do
    lost = queued_answer(status: "needs_review", last_error_code: "update_row_missing", update_requested_at: NOW, sent_at: NOW - 1.day, attempts: 4)
    lost.resolve_as_sent!(now: NOW)
    assert_equal [ "sent", nil, NOW - 1.day, 0 ], [ lost.status, lost.update_requested_at, lost.sent_at, lost.attempts ]

    created_maybe = queued_answer(status: "needs_review", last_error_code: "exhausted", update_requested_at: NOW, attempts: 9)
    created_maybe.resolve_as_sent!(now: NOW)
    assert_equal [ "sent", NOW, 0 ], [ created_maybe.status, created_maybe.update_requested_at, created_maybe.attempts ], "the update goes on, by marker"

    gone = queued_answer(status: "needs_review", last_error_code: "row_missing", airtable_record_id: "rec#{'C' * 14}", update_requested_at: NOW)
    gone.resolve_as_missing!(now: NOW)
    assert_equal [ "pending", nil, nil ], [ gone.status, gone.airtable_record_id, gone.update_requested_at ]
  end

  test "every update error code is allowed, and the codes that drop an update on 'it is in Airtable' are among them" do
    assert_empty %w[row_missing update_row_missing update_no_lookup] - NpsAirtablePush::ERROR_CODES
    assert_empty NpsAirtablePush::UPDATE_LOST_CODES - NpsAirtablePush::ERROR_CODES
  end
end
