require "test_helper"
require "rake"
require_relative "../../support/notifications_helper"

# The one-off that gives people who already answered a cadence row. Dry run by default, idempotent, never moves anything back.
class Nps::BackfillStatesTest < ActiveSupport::TestCase
  include NotificationsHelper

  NOW = Time.utc(2026, 11, 12, 12)

  setup do
    @user = create_user
    @other = create_user
  end

  def answer(user, at) = NpsResponse.create!(user: user, score: 8, answered_at: at, prompt_window_date: at.to_date)

  def backfill(apply: false) = Nps::BackfillStates.call(apply: apply, now: NOW)

  test "a dry run counts and writes nothing" do
    answer(@user, NOW - 10.days)
    answer(@other, NOW - 5.days)
    result = backfill
    assert_equal [ false, 2, 0, 0 ], [ result.applied, result.to_create, result.to_update, result.unchanged ]
    assert_equal 0, NpsState.count
  end

  test "applying creates a row from the latest answer" do
    answer(@user, NOW - 20.days)
    answer(@user, NOW - 10.days)
    backfill(apply: true)
    state = NpsState.find_by!(user_id: @user.id)
    assert_equal [ NOW - 10.days, 0 ], [ state.last_answered_at, state.dismissals_in_a_row ]
  end

  test "someone who was sent the old Slack DM and never answered gets no row: there is nothing to carry over" do
    Notification.create!(user: @other, kind: "nps_prompt", status: "sent", scheduled_for: NOW - 9.days, due_at: NOW - 9.days, sent_at: NOW - 9.days, subject_id: 20261103,
                         idempotency_key: "nps_prompt:old:1")
    backfill(apply: true)
    assert_nil NpsState.find_by(user_id: @other.id)
  end

  test "a rerun changes nothing, and a row that already exists only moves forward, counters untouched" do
    answer(@user, NOW - 10.days)
    existing = NpsState.create!(user: @user, last_answered_at: NOW - 1.day, dismissals_in_a_row: 2)
    first = backfill(apply: true)
    assert_equal [ 0, 0, 1 ], [ first.to_create, first.to_update, first.unchanged ]
    existing.reload
    assert_equal [ NOW - 1.day, 2 ], [ existing.last_answered_at, existing.dismissals_in_a_row ], "a live row is never moved back"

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
