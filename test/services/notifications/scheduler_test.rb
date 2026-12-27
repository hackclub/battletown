require "test_helper"
require_relative "../../support/notifications_helper"

class Notifications::SchedulerTest < ActiveSupport::TestCase
  include NotificationsHelper

  NOW = Time.utc(2026, 11, 11, 12, 0) # a Wednesday

  setup { @user = create_user } # onboarded, all days, 18:30 UTC, Slack id present

  def schedule(user = @user, now: NOW) = Notifications::Scheduler.schedule_next(user, now: now)

  test "inserts the next reminder with a deterministic idempotency key" do
    row = schedule
    assert row.pending?
    assert_equal "daily_reminder", row.kind
    assert_equal "slack_dm", row.channel
    assert_equal Time.utc(2026, 11, 11, 18, 30), row.scheduled_for
    assert_equal row.scheduled_for, row.due_at
    assert_equal 0, row.attempts
    assert_equal "daily_reminder:#{@user.id}:2026-11-11T18:30:00Z", row.idempotency_key
  end

  test "is idempotent: scheduling twice makes one row" do
    first = schedule
    assert_no_difference -> { Notification.count } do
      assert_equal first.id, schedule.id
      assert_equal first.id, schedule(now: NOW + 5.minutes).id
    end
  end

  test "stores no message text or contact details" do
    schedule
    columns = Notification.column_names
    assert_empty columns & %w[body text message content slack_id email]
  end

  test "nothing is scheduled for users who are not eligible" do
    assert_nil schedule(create_user(onboarded_at: nil))
    assert_nil schedule(create_user(slack_id: nil))
    assert_nil schedule(create_user(slack_id: ""))
    assert_nil schedule(create_user(coding_days: 0))
    assert_nil schedule(create_user(coding_time: nil))
    assert_nil schedule(create_user(time_zone: nil))
    assert_equal 0, Notification.count
  end

  test "removing the schedule cancels the pending reminder" do
    row = schedule
    @user.update!(coding_days: 0)
    assert_nil schedule
    assert row.reload.cancelled?
    assert_equal 0, Notification.pending.count
  end

  test "changing the schedule cancels the old reminder and queues the new one" do
    old = schedule
    @user.update!(coding_time: "20:00")
    fresh = schedule
    assert_not_equal old.id, fresh.id
    assert old.reload.cancelled?
    assert_equal Time.utc(2026, 11, 11, 20, 0), fresh.scheduled_for
    assert_equal [ fresh.id ], Notification.pending.pluck(:id)
  end

  test "going back to a previous schedule revives the cancelled row instead of colliding with its key" do
    original = schedule
    @user.update!(coding_time: "20:00")
    schedule
    @user.update!(coding_time: "18:30")
    again = schedule
    assert_equal original.id, again.id
    assert again.pending?
    assert_equal [ original.id ], Notification.pending.pluck(:id)
  end

  test "a reminder that was already sent is never queued again: the next one is the following day's" do
    row = schedule
    row.update!(status: "sent", sent_at: NOW)
    fresh = schedule(now: NOW + 1.minute)
    assert_not_equal row.id, fresh.id
    assert row.reload.sent?, "the sent row is left alone"
    assert_equal Time.utc(2026, 11, 12, 18, 30), fresh.scheduled_for
    assert_equal [ fresh.id ], Notification.pending.pluck(:id)
  end

  test "losing a race to another scheduler returns the winner's row" do
    winner = schedule
    key = winner.idempotency_key
    assert_equal winner.id, Notifications::Scheduler.create_or_find(@user, winner.scheduled_for, key).id
  end

  test "a different pending row for the same user is replaced, never duplicated" do
    schedule
    assert_equal 1, Notification.where(user: @user).pending.count
    schedule(now: NOW + 7.hours) # past 18:30 today, so the next one is tomorrow
    assert_equal 1, Notification.where(user: @user).pending.count
    assert_equal Time.utc(2026, 11, 12, 18, 30), Notification.pending.sole.scheduled_for
  end

  # --- one reminder per local day ---

  def send!(row, at: row.scheduled_for) = row.update!(status: "sent", sent_at: at)

  test "a later time on a day whose reminder was sent is queued for the next day, never a second one today" do
    send!(schedule) # 18:30 today
    @user.update!(coding_time: "21:00")
    assert_equal Time.utc(2026, 11, 12, 21, 0), schedule(now: Time.utc(2026, 11, 11, 19, 0)).scheduled_for
  end

  test "a new time on a day whose reminder has not gone out yet still comes today" do
    schedule # 18:30 today, pending
    @user.update!(coding_time: "21:00")
    assert_equal Time.utc(2026, 11, 11, 21, 0), schedule.scheduled_for
    assert_equal 1, Notification.pending.count
  end

  test "a time already past today is the next day's, never right away" do
    @user.update!(coding_time: "11:00")
    assert_equal Time.utc(2026, 11, 12, 11, 0), schedule.scheduled_for
  end

  test "a reminder held back by quiet hours past midnight counts for the day it was for, so the next day keeps its own" do
    user = create_user(coding_time: "23:15")
    row = schedule(user)
    assert_equal Time.utc(2026, 11, 11, 23, 15), row.scheduled_for
    send!(row, at: Time.utc(2026, 11, 12, 7, 0))
    assert_equal Time.utc(2026, 11, 12, 23, 15), schedule(user, now: Time.utc(2026, 11, 12, 7, 0)).scheduled_for
    user.update!(coding_time: "09:00") # changed that morning: Thursday's reminder at 09:00 is still Thursday's own
    assert_equal Time.utc(2026, 11, 12, 9, 0), schedule(user, now: Time.utc(2026, 11, 12, 8, 0)).scheduled_for
  end

  test "the local day follows the user's zone across a spring-forward change" do
    user = create_user(time_zone: "Eastern Time (US & Canada)")
    # Saturday 2027-03-13 18:30 EST (23:30 UTC) was sent; at 18:45 EST the time moves to 19:00. Clocks go forward that night.
    sent = schedule(user, now: Time.utc(2027, 3, 13, 12, 0))
    assert_equal Time.utc(2027, 3, 13, 23, 30), sent.scheduled_for
    send!(sent)
    user.update!(coding_time: "19:00")
    assert_equal Time.utc(2027, 3, 14, 23, 0), schedule(user, now: Time.utc(2027, 3, 13, 23, 45)).scheduled_for, "Sunday 19:00 EDT"
  end

  test "a reminder sent at local midnight leaves the rest of that day alone and the next midnight is the next day's" do
    user = create_user(time_zone: "Tokyo", coding_time: "00:00")
    sent = schedule(user, now: Time.utc(2026, 11, 11, 12, 0)) # Thursday 00:00 Tokyo
    assert_equal Time.utc(2026, 11, 11, 15, 0), sent.scheduled_for
    send!(sent)
    user.update!(coding_time: "23:59")
    assert_equal Time.utc(2026, 11, 13, 14, 59), schedule(user, now: Time.utc(2026, 11, 11, 15, 1)).scheduled_for, "Friday 23:59, not Thursday's"
    user.update!(coding_time: "00:00")
    assert_equal Time.utc(2026, 11, 12, 15, 0), schedule(user, now: Time.utc(2026, 11, 11, 15, 1)).scheduled_for, "Friday 00:00"
  end

  test "another user's sent reminder changes nothing" do
    other = create_user
    send!(schedule(other))
    assert_equal Time.utc(2026, 11, 11, 18, 30), schedule(@user, now: Time.utc(2026, 11, 11, 12, 0)).scheduled_for
  end

  test "uses the user's own time zone" do
    user = create_user(time_zone: "Eastern Time (US & Canada)", coding_days: 64) # Sunday 18:30 EST
    assert_equal Time.utc(2026, 11, 15, 23, 30), schedule(user).scheduled_for
  end
end
