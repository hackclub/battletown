require "test_helper"
require "rake"
require_relative "../../support/notifications_helper"

# The one-off that gives people who already answered or got a DM a cadence row. Dry run by default, idempotent, never moves anything back.
class Nps::BackfillStatesTest < ActiveSupport::TestCase
  include NotificationsHelper

  NOW = Time.utc(2026, 11, 12, 12)

  setup do
    @user = create_user
    @other = create_user
  end

  def answer(user, at) = NpsResponse.create!(user: user, score: 8, answered_at: at, prompt_window_date: at.to_date)

  def dm(user, at, status: "sent", key: SecureRandom.hex(6))
    Notification.create!(user: user, kind: "nps_prompt", status: status, scheduled_for: at, due_at: at, sent_at: status == "sent" ? at : nil, subject_id: Nps::Eligibility.subject_id(at.to_date), idempotency_key: key)
  end

  def backfill(apply: false) = Nps::BackfillStates.call(apply: apply, now: NOW)

  test "a dry run counts and writes nothing" do
    answer(@user, NOW - 10.days)
    dm(@other, NOW - 5.days)
    result = backfill
    assert_equal [ false, 2, 0, 0 ], [ result.applied, result.to_create, result.to_update, result.unchanged ]
    assert_equal 0, NpsState.count
  end

  test "applying creates a row from the latest answer and the latest sent DM, with the DMs after the answer as the unanswered count" do
    answer(@user, NOW - 20.days)
    answer(@user, NOW - 10.days)
    dm(@user, NOW - 25.days)
    dm(@user, NOW - 8.days)
    dm(@user, NOW - 4.days)
    dm(@user, NOW - 3.days, status: "cancelled")
    backfill(apply: true)
    state = NpsState.find_by!(user_id: @user.id)
    assert_equal [ NOW - 10.days, NOW - 4.days, 2 ], [ state.last_answered_at, state.last_dm_sent_at, state.dms_unanswered_in_a_row ]
  end

  test "someone who was sent DMs and never answered counts all of them" do
    dm(@other, NOW - 9.days)
    dm(@other, NOW - 6.days)
    backfill(apply: true)
    state = NpsState.find_by!(user_id: @other.id)
    assert_nil state.last_answered_at
    assert_equal [ NOW - 6.days, 2 ], [ state.last_dm_sent_at, state.dms_unanswered_in_a_row ]
  end

  test "a rerun changes nothing, and a row that already exists only moves forward, counters untouched" do
    answer(@user, NOW - 10.days)
    existing = NpsState.create!(user: @user, last_answered_at: NOW - 1.day, dismissals_in_a_row: 2, dms_unanswered_in_a_row: 1, last_seen_at: NOW)
    first = backfill(apply: true)
    assert_equal [ 0, 0, 1 ], [ first.to_create, first.to_update, first.unchanged ]
    existing.reload
    assert_equal [ NOW - 1.day, 2, 1 ], [ existing.last_answered_at, existing.dismissals_in_a_row, existing.dms_unanswered_in_a_row ], "a live row is never moved back"

    answer(@other, NOW - 3.days)
    assert_equal 1, backfill(apply: true).to_create
    again = backfill(apply: true)
    assert_equal [ 0, 0, 2 ], [ again.to_create, again.to_update, again.unchanged ]
  end

  test "an older value on an existing row is moved forward" do
    NpsState.create!(user: @user, last_answered_at: NOW - 30.days)
    answer(@user, NOW - 10.days)
    assert_equal 1, backfill(apply: true).to_update
    assert_equal NOW - 10.days, NpsState.find_by!(user_id: @user.id).last_answered_at
  end

  test "staff, simulated players and testers are skipped" do
    ghost = create_user(hca_uid: "sim!backfill")
    answer(ghost, NOW - 3.days)
    backfill(apply: true)
    assert_nil NpsState.find_by(user_id: ghost.id)
  end

  test "the rake task is a dry run unless APPLY=1" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("nps:backfill_states")
    answer(@user, NOW - 3.days)
    task = lambda do |apply|
      Rake::Task["nps:backfill_states"].reenable
      with_env("APPLY" => apply) { capture_io { Rake::Task["nps:backfill_states"].invoke }.first }
    end
    assert_match(/dry run \(APPLY=1 to write\) to_create=1/, task.call(nil))
    assert_equal 0, NpsState.count
    assert_match(/applied to_create=1/, task.call("1"))
    assert_equal 1, NpsState.count
  end
end
