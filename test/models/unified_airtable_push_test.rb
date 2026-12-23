require "test_helper"
require_relative "../support/unified_airtable_helper"

class UnifiedAirtablePushTest < ActiveSupport::TestCase
  include UnifiedAirtableHelper

  def push_for(ship) = UnifiedAirtablePush.find_by!(ship: ship)

  test "a new row is pending and due now, and holds nothing about the person or the project" do
    push = UnifiedAirtablePush.create!(ship: approved_ship(queued: false))

    assert_equal [ "pending", 0, nil, nil, nil, nil ], [ push.status, push.attempts, push.in_flight_at, push.airtable_record_id, push.last_error_code, push.pushed_at ]
    assert push.next_attempt_at
    assert_empty UnifiedAirtablePush.column_names & %w[email user_id name first_name last_name description repo_url demo_url code_url slack_id address birthday screenshot_url token]
  end

  test "one outbox row per ship (the unique index), and only the known statuses, codes and record ids" do
    ship = approved_ship
    assert_raises(ActiveRecord::RecordNotUnique) { UnifiedAirtablePush.create!(ship: ship) }
    assert_equal push_for(ship), UnifiedAirtablePush.create_or_find_by!(ship_id: ship.id), "a replay finds the row, never makes a second"
    assert_not UnifiedAirtablePush.new(ship: ship, status: "sent").valid?
    assert_not UnifiedAirtablePush.new(ship: ship, last_error_code: "Airtable said: bad value octo@example.com").valid?
    assert_not UnifiedAirtablePush.new(ship: ship, attempts: 11).valid?
    assert_not UnifiedAirtablePush.new(ship: ship, airtable_record_id: "nope").valid?
  end

  test "the database holds the same lines" do
    push = push_for(approved_ship)

    assert_raises(ActiveRecord::StatementInvalid) { push.update_columns(status: "sent") }
    assert_raises(ActiveRecord::StatementInvalid) { push.update_columns(last_error_code: "Not A Code") }
    assert_raises(ActiveRecord::StatementInvalid) { push.update_columns(attempts: 11) }
    assert_raises(ActiveRecord::StatementInvalid) { push.update_columns(airtable_record_id: "recTOOSHORT") }
    assert_raises(ActiveRecord::StatementInvalid) { push.update_columns(status: "pushed") } # pushed needs pushed_at
    assert_raises(ActiveRecord::StatementInvalid) { push.update_columns(status: "awaiting_signin") } # waiting for a sign-in needs awaiting_since
  end

  test "one outbox row per Airtable record (a partial unique index: many rows have none)" do
    approved_ship(status: "pushed", pushed_at: NOW, airtable_record_id: "rec00000000000001")
    second = push_for(approved_ship)
    third = push_for(approved_ship)

    assert_nothing_raised { third.update_columns(airtable_record_id: nil) }
    assert_raises(ActiveRecord::RecordNotUnique) { second.update_columns(status: "pushed", pushed_at: NOW, airtable_record_id: "rec00000000000001") }
  end

  test "every error code is a short code the database and Airtable::Error accept" do
    assert(UnifiedAirtablePush::ERROR_CODES.all? { |code| code.match?(Airtable::Error::CODE_FORMAT) })
  end

  test "deleted with the ship, and so with the project and the person (ON DELETE CASCADE)" do
    ship = approved_ship
    push = push_for(ship)

    User.where(id: ship.user_id).delete_all

    assert_not UnifiedAirtablePush.exists?(push.id)
  end

  test "a person settles a doubtful row: pushed (nothing more to create) or missing (one more try, which looks first)" do
    found = push_for(approved_ship(status: "needs_review", attempts: 8, last_error_code: "exhausted"))
    lost = push_for(approved_ship(status: "needs_review", attempts: 8, last_error_code: "refused_422", create_attempted_at: NOW - 1.day, refusals: 3,
                                  first_refused_at: NOW - 1.day))

    found.resolve_as_pushed!(now: NOW)
    lost.resolve_as_missing!(now: NOW)

    assert_equal [ "pushed", NOW, nil ], [ found.status, found.pushed_at, found.last_error_code ]
    assert_equal [ "pending", 0, NOW, nil, 0, nil ], [ lost.status, lost.attempts, lost.next_attempt_at, lost.last_error_code, lost.refusals, lost.first_refused_at ]
    assert_equal NOW - 1.day, lost.create_attempted_at, "never cleared: the next try looks the ship up by its Ship ID before any create"
    assert lost.create_attempted?
  end

  test "the refusal streak has a start time whenever it is counted" do
    push = push_for(approved_ship)

    assert_raises(ActiveRecord::StatementInvalid) { push.update_columns(refusals: 1) }
  end

  test "counts by status, every status present" do
    approved_ship
    approved_ship(status: "pushed", pushed_at: NOW)

    assert_equal({ "pending" => 1, "awaiting_signin" => 0, "awaiting_eligibility" => 0, "pushed" => 1, "failed" => 0, "skipped" => 0, "needs_review" => 0 }, UnifiedAirtablePush.counts)
  end
end
