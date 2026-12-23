require "test_helper"
require "rake"
require_relative "../../support/pacing_helper"

# Dms::StreakSaver as the decider's critical candidate: a streak of 3 or more days whose day has not counted, at the player's own time, never while the cooldown
# still blocks today's mark, and not for a streak a ready freeze already protects.
class Dms::StreakSaverTest < ActiveSupport::TestCase
  include PacingHelper

  EVENING = Time.utc(2026, 12, 9, 19, 45)

  setup do
    seed_pacing
    @user = pacing_player
    streak_of(@user, 3, through: EVENING)
    use_up_freeze(@user)
    travel_to EVENING
  end

  teardown { travel_back }

  def use_up_freeze(user) = DailyResult.where(user_id: user.id).update_all(freeze_available: false)

  def saver(user = @user, now: Time.current) = Dms::StreakSaver.candidate(Dms::Pacing::State.new(user, now: now))

  test "the seeded message is off, and is in the critical lane" do
    DmMessage.where(key: "streak_saver").update_all(enabled: false)
    seeded = dm_row("streak_saver")
    assert_not seeded.enabled?
    assert_equal [ "scheduled", "critical" ], [ seeded.trigger, seeded.lane ]
  end

  test "a player with a 3 day streak and no coding yet tonight is a candidate, with the streak, next day and bonus from the real ramp" do
    candidate = saver
    assert_equal [ "streak_saver", "critical", :streak ], [ candidate.key, candidate.lane, candidate.need ]
    vars = candidate.vars
    assert_equal [ 3, 4, "2026-12-09" ], vars.values_at(:streak_days, :next_day, :date)
    assert_equal Dashboard::Presenter.percent_text(Game::BonusRamp.bps(4)), vars[:next_bonus]
    assert_equal 15, vars[:mark_minutes]
    assert_equal "A 15-minute", vars[:mark_session]
    assert_equal "", vars[:freeze_note] # no freeze left: nothing is said about it
    assert_equal "streak_saver:2026-12-09", candidate.subject_key
  end

  test "with a ready freeze only a streak of 7 or more is reminded, and the copy says what is kept" do
    DailyResult.where(user_id: @user.id).update_all(freeze_available: true)
    assert_nil saver
    long = pacing_player
    streak_of(long, 7, through: EVENING)
    candidate = saver(long)
    assert_equal 7, candidate.vars[:streak_days]
    assert_equal " you have a streak freeze, which is used if you don't code today :).", candidate.vars[:freeze_note]
  end

  test "a streak under 3 days, a day that already counted, no zone or no streak is not a candidate" do
    short = pacing_player
    streak_of(short, 2, through: EVENING)
    use_up_freeze(short)
    assert_nil saver(short)
    assert_nil saver(pacing_player)
    code(@user, TODAY, 20)
    assert_nil saver

    blank = pacing_player
    streak_of(blank, 3, through: EVENING)
    blank.update_columns(time_zone: nil)
    assert_nil saver(blank)
  end

  test "it waits for the player's own time: 19:30 by default, an hour after their usual mark plus three" do
    assert_nil saver(now: Time.utc(2026, 12, 9, 19, 29))
    assert saver(now: Time.utc(2026, 12, 9, 19, 30))

    early = pacing_player
    streak_of(early, 3, through: EVENING)
    use_up_freeze(early)
    DailyResult.where(user_id: early.id, quick_met: true).update_all(last_mark_at: Time.utc(2026, 12, 8, 13, 0)) # usual mark 13:00, plus 3 hours is 16:00: clamped to 18:00
    assert_nil saver(early, now: Time.utc(2026, 12, 9, 17, 59))
    assert saver(early, now: Time.utc(2026, 12, 9, 18, 0))
  end

  test "a night coder, whose mark comes after 22:00 on most days, is skipped" do
    owl = pacing_player
    streak_of(owl, 3, through: EVENING)
    use_up_freeze(owl)
    DailyResult.where(user_id: owl.id, quick_met: true).update_all(last_mark_at: Time.utc(2026, 12, 8, 23, 0))
    assert_nil saver(owl, now: Time.utc(2026, 12, 9, 21, 0))
  end

  test "it is never a candidate while the cooldown still blocks today's mark" do
    snapshot = Dashboard::Streaks.call(user: @user, today: TODAY, config: Game::Config.current)
    blocked = snapshot.with(cooldown_ends_at: EVENING + 1.hour)
    stub_method(Dashboard::Streaks, :call, ->(**) { blocked }) { assert_nil saver }
  end

  test "once the first message went, a streak of 7 or more gets one last call at 21:15 and a short streak gets none" do
    long = pacing_player
    streak_of(long, 7, through: EVENING)
    first = saver(long)
    assert Dms::Engine.offer(user: long, key: "streak_saver", subject_key: first.subject_key, vars: first.vars, buttons_vars: first.buttons_vars)
    assert_nil saver(long, now: Time.utc(2026, 12, 9, 20, 59))
    last = saver(long, now: Time.utc(2026, 12, 9, 21, 15))
    assert_equal "streak_saver:2026-12-09:last", last.subject_key
    assert last.meta["last_call"]

    short = saver
    Dms::Engine.offer(user: @user, key: "streak_saver", subject_key: short.subject_key, vars: short.vars, buttons_vars: short.buttons_vars)
    assert_nil saver(now: Time.utc(2026, 12, 9, 21, 15)), "a streak of 3 gets the one message only"
  end

  test "the evening is the player's own: 19:30 in Tokyo is 10:30 UTC" do
    tokyo = pacing_player.tap { |user| user.update_columns(time_zone: "Asia/Tokyo") }
    streak_of(tokyo, 3, through: Time.utc(2026, 12, 9, 10, 30))
    use_up_freeze(tokyo)
    assert saver(tokyo, now: Time.utc(2026, 12, 9, 10, 30))
    assert_nil saver(tokyo, now: Time.utc(2026, 12, 9, 10, 0))
  end

  test "the rake task decides for players, records its run, and is on the schedule every 15 minutes" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("dms:decide")
    capture_io { Rake::Task["dms:decide"].execute }
    assert_equal 1, JobRun.where(name: "dms:decide").count
    assert_equal 15, JobSchedule.jobs.fetch("dms:decide")[:interval_minutes]
  end
end
