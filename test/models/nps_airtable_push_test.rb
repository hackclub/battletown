require "test_helper"
require_relative "../support/airtable_stub_helper"

class NpsAirtablePushTest < ActiveSupport::TestCase
  include AirtableStubHelper

  test "a new row is pending, due now, with a random key, and holds nothing about the person" do
    push = queued_answer
    fresh = NpsAirtablePush.create!(nps_response: queued_answer.nps_response.dup.tap { |copy| copy.prompt_window_date = Date.new(2026, 1, 1); copy.save! })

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
end
