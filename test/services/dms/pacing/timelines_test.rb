require "test_helper"
require_relative "../../../support/pacing_helper"

# The five worked timelines of docs/dm-pacing-proposal-2026-12-09.md section 6, played through the real decider, dispatcher (fake adapter) and ledger with
# travel_to. Each step says which message went (or that none did).
class Dms::Pacing::TimelinesTest < ActiveSupport::TestCase
  include PacingHelper

  SAT = Time.utc(2026, 12, 12) # a Saturday

  setup do
    seed_pacing
    @user = pacing_player
    connect_hackatime(@user)
  end

  teardown { travel_back }

  def synced!(at) = @user.hackatime_connection.update_columns(last_synced_at: at)

  def at(hour, minute = 0, day: SAT) = day + hour.hours + minute.minutes

  def texts = adapter.calls.map { |call| call[:text] }

  def updates = adapter.updates.map { |update| update[:text] }

  test "story A: codes 3 hours straight on a Saturday, the first goal day" do
    coded(@user, from: at(12, 0, day: SAT - 1.day), minutes: 150) # 2.5 hours on the ship clock at 14:00, not yet settled into a day
    coded(@user, from: at(14), minutes: 65)
    synced!(at(15, 5))
    first = decide_at(@user, at(15, 5))
    assert_equal "commit_reminder", first.dm_message.key, "message 1 at 15:05 is the commit message with the cheer folded in as its first line"
    assert_equal "milestone_first_session", DmSend.find_by(host_send_id: first.id).dm_message.key
    assert_equal 1, adapter.calls.size
    assert_includes texts.first.downcase, "commit"

    pressed_committed(@user, at(15, 12))
    coded(@user, from: at(15, 5), minutes: 60)
    synced!(at(16, 5))
    second = decide_at(@user, at(16, 5))
    assert_equal "ship_reminder_dm", second.dm_message.key, "ship step 1 at 16:05"
    assert_equal 2, adapter.calls.size
    assert_equal 1, adapter.updates.size, "message 1 became a past-tense line (no buzz)"
    assert_includes updates.first, "Committed"
    assert_equal [ "later" ], second.vars[Dms::Pacing::Extras::BUTTONS] - [ "commit_link" ]
    assert_includes second.vars[Dms::Pacing::Extras::BUTTONS], "commit_link", "55 uncommitted minutes: a Commit button joins the ship step"

    coded(@user, from: at(16, 5), minutes: 55)
    synced!(at(17, 0))
    third = decide_at(@user, at(17, 5))
    assert_equal "ship_last_call", third.dm_message.key, "ship step 2 at 17:05, once the player is idle"
    assert_equal 3, adapter.calls.size
    assert_includes updates.last, "Superseded", "message 2 is stripped of its buttons"

    shipped(@user, at(17, 20), 5 * 3600 + 40 * 60)
    decide_at(@user, at(17, 20))
    assert_includes updates.last, "Ship sent", "message 3 is edited to the result"
    assert_equal 3, adapter.calls.size, "nothing new was sent: 3 DMs in about 2 hours"
  end

  # A day of coding, settled into the streak after it ends.
  def day!(day, from_hour, minutes)
    coded(@user, from: day + from_hour.hours, minutes: minutes)
  end

  def settle!(through) = Game::Settle.call(@user, through: through)

  def keys_sent = DmSend.where(status: "sent", host_send_id: nil).order(:id).map { |send| send.dm_message.key }

  test "story B: codes 40 minutes a day around 19:00" do
    mon = Time.utc(2026, 12, 14) # a Monday, ship clock starts at 0
    @user.update_columns(pace_minutes: 30) # a daily goal of 30 minutes, reached each day
    day!(mon, 19, 40)
    synced!(mon + 20.hours + 5.minutes)
    first = decide_at(@user, mon + 20.hours + 5.minutes)
    assert_equal "milestone_first_session", first.dm_message.key, "Monday 20:05: one message, the milestone (the cheer yields to it, as the cheer always has)"
    assert_equal 1, adapter.calls.size, "no commit message: 40 minutes only"

    tue = mon + 1.day
    settle!(tue + 1.hour)
    day!(tue, 19, 40)
    synced!(tue + 20.hours + 5.minutes)
    commit = decide_at(@user, tue + 20.hours + 5.minutes)
    assert_equal "commit_reminder", commit.dm_message.key, "Tuesday: 80 minutes uncommitted, a commit message at the first idle run"
    pressed_committed(@user, tue + 20.hours + 10.minutes)

    wed = mon + 2.days
    settle!(wed + 1.hour)
    day!(wed, 19, 40)
    synced!(wed + 20.hours + 5.minutes)
    cheer = decide_at(@user, wed + 20.hours + 5.minutes)
    assert_equal "cheer", cheer.dm_message.key, "Wednesday is a streak of 3: one cheer"
    assert_includes updates.last, "Committed", "the Tuesday card became a past-tense line"

    [ 3, 4, 5 ].each do |offset|
      day = mon + offset.days
      settle!(day + 1.hour)
      day!(day, 19, 40)
      synced!(day + 20.hours + 5.minutes)
      decide_at(@user, day + 20.hours + 5.minutes)
    end
    assert_equal %w[milestone_first_session commit_reminder cheer], keys_sent.first(3)
    assert_equal 0, keys_sent.count { |key| key.start_with?("ship_") }, "the ship clock is 4.0 hours on Saturday: no ship step yet"

    sun = mon + 6.days
    settle!(sun + 1.hour)
    day!(sun, 19, 40)
    synced!(sun + 20.hours + 5.minutes)
    step1 = decide_at(@user, sun + 20.hours + 5.minutes)
    assert_equal "ship_reminder_dm", step1.dm_message.key, "Sunday 20:05: ship step 1, idle and daytime, sent with Ship and Later"
    assert_includes step1.vars[Dms::Pacing::Extras::BUTTONS], "later"
    step1.update!(acted_at: sun + 20.hours + 7.minutes, action: "later") # they tap Later

    next_mon = mon + 7.days
    settle!(next_mon + 1.hour)
    day!(next_mon, 19, 40)
    synced!(next_mon + 20.hours + 5.minutes)
    step2 = decide_at(@user, next_mon + 20.hours + 5.minutes)
    assert_equal "ship_last_call", step2.dm_message.key, "the next evening the clock is 5.33 hours, headroom equals their typical session: step 2"
    assert_nil DmSend.joins(:dm_message).where(dm_messages: { key: "ship_costing" }).first, "no step 3: they stopped before the line"
  end

  test "story C: ignores everything, and the level falls to Quiet after five ignored comfort messages" do
    mon = Time.utc(2026, 12, 14)
    4.times do |n|
      day = mon + n.days
      settle!(day + 1.hour) if n.positive?
      day!(day, 16, 65)
      synced!(day + 18.hours + 5.minutes)
      decide_at(@user, day + 18.hours + 5.minutes)
    end
    keys = keys_sent
    assert_equal "commit_reminder", keys.first, "Monday: one merged message, the commit message with the milestone folded in as its first line"
    assert_equal "milestone_first_session", DmSend.find_by(host_send_id: DmSend.where(status: "sent").order(:id).first.id).dm_message.key
    assert_not_includes keys, "ship_costing"
    sent = DmSend.where(status: "sent", host_send_id: nil).order(:id).to_a
    assert sent.size <= 5, "four ignored days send only a few messages (about 3 DMs a week plus the ship steps)"
    assert_equal 0, DmDecision.swallowed.count, "no critical message was swallowed"

    # Quiet: five ignored comfort messages in a row
    5.times { |n| ignored_comfort!(mon + 10.days + n.days) }
    assert_equal :quiet, Dms::Pacing::Fatigue.level(@user, now: mon + 20.days)
    DmSend.delete_all
    assert_equal :normal, Dms::Pacing::Fatigue.level(@user, now: mon + 20.days)
  end

  def ignored_comfort!(day)
    message = DmMessage.find_by!(key: "commit_reminder")
    DmSend.create!(user: @user, dm_message: message, dm_variant: message.variants.first, subject_key: "commit:#{day.to_i}", status: "sent", sent_at: day + 10.hours, vars: {})
  end

  test "story D: a player whose commits are on GitHub gets a milestone cheer and ship step 1, and no commit message" do
    # six earlier streak days, already shipped, so the ship clock starts at 1.2 hours at 13:00 (72 minutes coded at 11:00)
    6.times { |n| coded(@user, from: SAT - (6 - n).days + 14.hours, minutes: 15) }
    shipped(@user, SAT - 1.hour, 6 * 15 * 60)
    settle!(SAT + 1.hour)
    coded(@user, from: SAT + 11.hours, minutes: 72)
    coded(@user, from: SAT + 13.hours, minutes: 65)
    synced!(SAT + 14.hours + 5.minutes)
    landed = Dashboard::NextStep::Result.new(step: :keep_working, window_seconds: 0, uncommitted_seconds: 40 * 60, goal_seconds: 3600, today_seconds: 0, commit_known: true)
    stub_method(Dashboard::NextStep, :for_user, ->(*, **) { landed }) do
    stub_method(Dms::CommitShipReminder, :automatic_commit_tracking?, ->(*) { true }) do
      assert_nil decide_at(@user, SAT + 14.hours + 5.minutes), "14:05: still coding, so the cheer waits for the player to stop (nothing cannot-wait is due)"
      coded(@user, from: SAT + 14.hours + 5.minutes, minutes: 120)
      synced!(SAT + 16.hours + 5.minutes)
      assert_nil decide_at(@user, SAT + 16.hours + 5.minutes), "16:05: clock under 4.5 hours, and no commit message at any point"
      coded(@user, from: SAT + 16.hours + 5.minutes, minutes: 25)
      synced!(SAT + 17.hours + 5.minutes)
      step1 = decide_at(@user, SAT + 17.hours + 5.minutes)
      assert_equal "ship_reminder_dm", step1.dm_message.key
      assert_equal "cheer", DmSend.find_by(host_send_id: step1.id)&.dm_message&.key, "the 7 day milestone cheer rides along as the first line"
      assert_not_includes step1.vars[Dms::Pacing::Extras::BUTTONS].to_a, "commit_link", "no commit button, because commits are tracked"
      assert_equal 1, adapter.calls.size, "one message in total"
    end
    end
    assert_not_includes keys_sent, "commit_reminder"
  end

  test "story E: codes late at night, the 21:45 pre-quiet catch and the morning ship step with nothing replayed" do
    # five earlier night sessions (20:00 to 23:30), shipped; then 3.0 hours on the ship clock by 21:45
    5.times { |n| coded(@user, from: SAT - (6 - n).days + 20.hours, minutes: 210) }
    shipped(@user, SAT - 10.minutes, 5 * 210 * 60)
    coded(@user, from: SAT + 18.hours + 45.minutes, minutes: 180)
    synced!(SAT + 21.hours + 45.minutes)
    early = decide_at(@user, SAT + 21.hours + 45.minutes, trigger: :tick)
    assert_equal "ship_reminder_dm", early&.dm_message&.key, "21:45: the pre-quiet catch sends step 1 early"
    assert_includes texts.last, "probably pass"

    coded(@user, from: SAT + 23.hours, minutes: 210)
    synced!(SAT + 26.hours + 30.minutes)
    assert_nil decide_at(@user, SAT + 24.hours, trigger: :tick), "midnight is quiet"
    assert_nil decide_at(@user, SAT + 31.hours, trigger: :tick), "07:00 on Sunday: weekend quiet hours end at 08:30, and last activity was 02:30"
    assert_equal 0, Notification.where(kind: "dm", status: "queued").count, "no backlog is queued"
    morning = decide_at(@user, SAT + 32.hours + 30.minutes, trigger: :tick)
    assert_equal "ship_costing", morning&.dm_message&.key, "08:30: past the line, unshipped, step 3"
  end
end
