require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/hackatime_helper"

# The streak corner (Dashboard::Streak): the game's own 15-minute streak (Dashboard::Streaks, Game::StreakCalculator) at the player's own local date,
# and the player's own daily-goal streak (Game::DailyGoals).
class Dashboard::StreakTest < ActiveSupport::TestCase
  include CoinsHelper
  include BossesHelper
  include HackatimeHelper

  # A Saturday, midday UTC: the 14th is "today" for a UTC user.
  NOW = Time.utc(2026, 11, 14, 12)
  TODAY = Date.new(2026, 11, 14)
  QUICK = 900

  setup do
    @user = build_user(created_on: TODAY - 30)
    connect_hackatime(@user)
  end

  def streak(user = @user, now: NOW)
    Game::Settle.call(user, through: now)
    Dashboard::Presenter.new(user: user, now: now).streak
  end

  def code(dates, seconds: QUICK, user: @user) = Array(dates).each { |date| add_hours(user, date, seconds) }

  test "the config's mark names it: no streak yet is day 0 with today's minutes toward the mark" do
    view = streak
    assert_equal :start, view.state
    assert_equal 0, view.days
    assert_equal "0 days", view.days_text
    assert_equal "15-min streak", view.title
    assert_equal 15, view.target_minutes
    assert_equal "0 of 15 min today", view.progress_text
    assert_equal "0 of 15 minutes today", view.progress_words
    assert_equal "Code 15 min in a day to start one.", view.note
    assert_not view.running?
  end

  test "the mark is read from config, never written in: a 20-minute mark says 20" do
    original = Game::Config.current
    Game::Config.instance_variable_set(:@current, original.with(quick_seconds: 1200))
    view = streak
    assert_equal "20-min streak", view.title
    assert_equal "0 of 20 min today", view.progress_text
  ensure
    Game::Config.instance_variable_set(:@current, original)
  end

  test "one day: today reaching the mark is day one" do
    code(TODAY)
    view = streak
    assert_equal :done, view.state
    assert_equal 1, view.days
    assert_equal "1 day", view.days_text
    assert_equal "15 min today", view.progress_text
    assert_equal 15, view.progress_value
    assert_equal "Today counts. See you tomorrow.", view.note
    assert view.running?
  end

  test "exactly the mark counts and a second less does not" do
    code(TODAY, seconds: QUICK - 1)
    assert_equal :start, streak.state
    code(TODAY, seconds: 1)
    assert_equal :done, streak.state
  end

  test "many days: settled days carry the streak and today adds one only once it reaches the mark" do
    code((TODAY - 3)..(TODAY - 1))
    code(TODAY, seconds: 300)
    view = streak
    assert_equal :alive, view.state
    assert_equal 3, view.days
    assert_equal "5 of 15 min today", view.progress_text
    assert_equal "Code 10 more min to keep it.", view.note

    code(TODAY, seconds: 900)
    view = streak
    assert_equal :done, view.state
    assert_equal 4, view.days
    assert_equal "20 min today", view.progress_text
    assert_equal 15, view.progress_value, "the bar stops at the mark"
  end

  test "the same days as the profile and the coin ramp: the streak is Dashboard::Streaks' quick_days" do
    code((TODAY - 5)..(TODAY - 1))
    view = streak
    assert_equal Dashboard::Streaks.call(user: @user, today: TODAY).quick_days, view.days
    assert_equal DailyResult.where(user_id: @user.id).chronological.last.streak_15, view.days
  end

  test "a missed day is forgiven once by the freeze, as the game does: the streak is kept, not added to" do
    code((TODAY - 4)..(TODAY - 2)) # yesterday missed
    view = streak
    assert_equal :frozen, view.state
    assert_equal 3, view.days
    assert_equal "Your freeze saved it. Code today.", view.note
  end

  test "broken yesterday: the freeze was already spent, so the miss ended it" do
    code((TODAY - 5)..(TODAY - 3)) # the 11th, 12th (frozen) and 13th missed
    view = streak
    assert_equal :broken, view.state
    assert_equal 0, view.days
    assert_equal "Streak ended. Start a new one today.", view.note
    assert_equal "Best: 3 days", view.best_text
  end

  test "an old break is not news: a streak that ended days ago starts again plainly" do
    code((TODAY - 9)..(TODAY - 7))
    assert_equal :start, streak.state
  end

  test "just broken also when the closed days are not settled yet (read live in the grace hours)" do
    code((TODAY - 5)..(TODAY - 3))
    early = Time.utc(2026, 11, 14, 3) # before the 13th settles (midnight plus 6 hours)
    view = streak(now: early)
    assert_equal :broken, view.state
    assert_equal DailyResult.where(user_id: @user.id).maximum(:local_date), TODAY - 2, "the 13th is not settled yet"
  end

  test "at risk only late on the player's own day, with no freeze left to cover a miss" do
    code((TODAY - 4)..(TODAY - 2)) # yesterday used the freeze
    assert_equal :frozen, streak(now: Time.utc(2026, 11, 14, 17, 59)).state
    view = streak(now: Time.utc(2026, 11, 14, 18))
    assert_equal :at_risk, view.state
    assert_equal "Ends at midnight. Code 15 more min.", view.note

    fresh = build_user(created_on: TODAY - 30)
    connect_hackatime(fresh, uid: "4243")
    code((TODAY - 2)..(TODAY - 1), user: fresh) # the freeze is still ready: a miss today would be covered
    assert_equal :alive, streak(fresh, now: Time.utc(2026, 11, 14, 22)).state
  end

  test "today is the player's own local date, not UTC's" do
    @user.update_columns(time_zone: "America/Los_Angeles")
    evening = Time.utc(2026, 11, 14, 5) # 21:00 on the 13th in Los Angeles
    code(TODAY - 1)
    code(TODAY, seconds: 600) # tomorrow there: not today
    view = streak(now: evening)
    assert_equal :done, view.state
    assert_equal 1, view.days
    assert_equal "15 min today", view.progress_text
  end

  test "the evening is counted in the player's zone across the end of daylight saving time" do
    user = build_user(time_zone: "America/New_York", created_on: Date.new(2026, 10, 20))
    connect_hackatime(user, uid: "4244")
    code(Date.new(2026, 10, 25)..Date.new(2026, 10, 27), user: user)
    code(Date.new(2026, 10, 29)..Date.new(2026, 10, 31), user: user) # the 28th used the freeze, so a miss now would end it
    # 22:30 UTC on 1 November is 17:30 in New York after the clocks went back (it would have been 18:30 the day before).
    assert_equal :alive, streak(user, now: Time.utc(2026, 11, 1, 22, 30)).state
    assert_equal :at_risk, streak(user, now: Time.utc(2026, 11, 1, 23, 30)).state
    # 04:30 UTC on 2 November is still 1 November (23:30) in New York: hours on the 1st are today's.
    code(Date.new(2026, 11, 1), user: user)
    view = streak(user, now: Time.utc(2026, 11, 2, 4, 30))
    assert_equal :done, view.state
    assert_equal 7, view.days
  end

  test "no Hackatime connection and nothing coded: nothing to show (the Connect Hackatime step comes first)" do
    @user.hackatime_connection.destroy!
    assert_nil streak(@user.reload)
    code(TODAY, seconds: 60)
    assert_not_nil streak, "time from somewhere (a manual credit) is still shown"
  end

  # --- the player's own daily-goal streak ---

  test "the goal half: today's minutes toward the goal in effect today, named from it" do
    code(TODAY, seconds: 1200)
    goal = streak.goal
    assert_equal "60-min goal streak", goal.title
    assert_equal 60, goal.minutes_goal
    assert_equal "20 of 60 min today", goal.progress_text
    assert_equal "40 more min for today's goal.", goal.note
    assert_nil goal.upcoming_text
  end

  test "a goal changed today starts tomorrow: today keeps the old goal and the corner says what comes" do
    code(TODAY, seconds: 2400)
    Game::DailyGoals.change(@user, 30, now: NOW)
    goal = streak.goal
    assert_equal 60, goal.minutes_goal, "today's goalposts never move"
    assert_not goal.met
    assert_equal 30, goal.upcoming_minutes
    assert_equal "From tomorrow your goal is 30 min a day.", goal.upcoming_text
    tomorrow = streak(now: NOW + 1.day).goal
    assert_equal 30, tomorrow.minutes_goal
    assert_nil tomorrow.upcoming_text
    assert_equal 0, tomorrow.days, "the 14th was settled against the 60-minute goal it had: 40 minutes did not meet it"
    assert_equal 60, DailyResult.find_by!(user_id: @user.id, local_date: TODAY).personal_goal_minutes
  end

  test "the goal streak counts each day against that day's own goal" do
    code((TODAY - 3)..(TODAY - 1), seconds: 40 * 60)
    DailyGoal.create!(user: @user, personal_goal_starts_on: TODAY - 2, personal_goal_minutes: 30) # the 12th and 13th had a 30-minute goal, the 11th the game's 60
    code(TODAY, seconds: 40 * 60)
    goal = streak.goal
    assert_equal 30, goal.minutes_goal
    assert goal.met
    assert_equal 3, goal.days # 12th, 13th, today; the 11th (40 of 60) did not count
    assert_equal "Goal met today.", goal.note
  end

  # --- the coin bonus line (Game::BonusRamp, said only in the corner) ---

  PAID = "bonus coins on today's hours when you ship them (approved after today settles, 6 hours after midnight)."

  test "no streak yet: today would be day one, so the first value of the ramp" do
    view = streak
    assert_equal "Hit 15 min to start a streak: +5% #{PAID}", view.bonus_text
    assert_equal "+5% ship bonus", view.bonus_short
  end

  test "mid-streak, today not reached: the percent today would earn as the next streak day" do
    code((TODAY - 3)..(TODAY - 1))
    view = streak
    assert_equal "Hit 15 min for +9.2% #{PAID}", view.bonus_text # day 4 of the ramp
    assert_equal "+9.2% ship bonus", view.bonus_short
  end

  test "today reached: what today earns, and what keeping it tomorrow earns" do
    code((TODAY - 3)..TODAY)
    view = streak
    assert_equal "+9.2% #{PAID} Keep it tomorrow for +10.3%.", view.bonus_text
    assert_equal "+9.2% ship bonus", view.bonus_short
  end

  test "at the top of the ramp there is no higher number to promise for tomorrow" do
    code((TODAY - 20)..TODAY)
    assert_equal "+20% #{PAID}", streak.bonus_text
  end

  test "after a freeze day: it earned no bonus, said so, and today still earns the next day's percent" do
    code((TODAY - 4)..(TODAY - 2))
    view = streak
    frozen = DailyResult.find_by!(user_id: @user.id, local_date: TODAY - 1)
    assert frozen.freeze_used
    assert_equal 0, frozen.bonus_bps, "the game pays nothing on a freeze day"
    assert_equal "The freeze day earned no bonus. Hit 15 min for +9.2% #{PAID}", view.bonus_text
  end

  test "just broken: back to the first value" do
    code((TODAY - 5)..(TODAY - 3))
    assert_equal "Hit 15 min to start a streak: +5% #{PAID}", streak.bonus_text
  end

  test "every number comes from config: a different ramp says different numbers, and a ramp of zeros says nothing" do
    original = Game::Config.current
    Game::Config.instance_variable_set(:@current, original.with(ramp_bps: [ 250, 1250 ].freeze))
    code(TODAY)
    view = streak
    assert_equal "+2.5% #{PAID} Keep it tomorrow for +12.5%.", view.bonus_text
    Game::Config.instance_variable_set(:@current, original.with(ramp_bps: [ 0 ].freeze))
    assert_nil streak.bonus_text
    assert_nil streak.bonus_short
  ensure
    Game::Config.instance_variable_set(:@current, original)
  end

  test "the welcome-back boost is the figure the code would pay (Presenter#active_bonus_bps), never a second copy of the rule" do
    code(TODAY - 10)
    code(TODAY)
    with_feature(:returning) do
      view = streak
      assert_equal 1030, Dashboard::Presenter.new(user: @user, now: NOW).active_bonus_bps
      # Day one of the ramp is 5%; the welcome-back floor makes it 10.3%, and tomorrow too, so there is no higher number to name.
      assert_equal "+10.3% #{PAID}", view.bonus_text
    end
  end

  # --- the phone-length lines (one line each in the narrow plate) ---

  test "every state has a short line for a phone, and a pending goal says just the number" do
    fresh = build_user(created_on: TODAY - 30)
    connect_hackatime(fresh, uid: "4246")
    assert_equal "15 min starts it.", streak(fresh).note_short
    code((TODAY - 3)..(TODAY - 1))
    code(TODAY, seconds: 300)
    assert_equal "10 min to go.", streak.note_short
    code(TODAY, seconds: 600)
    assert_equal "Today counts.", streak.note_short
    Game::DailyGoals.change(@user, 45, now: NOW)
    assert_equal "Tomorrow: 45 min.", streak.goal.upcoming_short
  end

  test "the short lines of the freeze, the late hours and a break" do
    code((TODAY - 4)..(TODAY - 2))
    assert_equal "Freeze saved it.", streak.note_short
    assert_equal "Ends at midnight.", streak(now: Time.utc(2026, 11, 14, 19)).note_short
    broken = build_user(created_on: TODAY - 30)
    connect_hackatime(broken, uid: "4245")
    code((TODAY - 5)..(TODAY - 3), user: broken)
    assert_equal "Streak ended.", streak(broken).note_short
  end

  test "the wait before a day settles is read from config (streaks.grace_hours), never written in" do
    original = Game::Config.current
    Game::Config.instance_variable_set(:@current, original.with(grace_seconds: 3 * 3600))
    assert_equal "Hit 15 min to start a streak: +5% bonus coins on today's hours when you ship them (approved after today settles, 3 hours after midnight).",
                 streak.bonus_text
    Game::Config.instance_variable_set(:@current, original.with(grace_seconds: 3600))
    assert_match(/approved after today settles, 1 hour after midnight\)\.\z/, streak.bonus_text)
    Game::Config.instance_variable_set(:@current, original.with(grace_seconds: 0))
    assert_match(/approved after today settles, at midnight\)\.\z/, streak.bonus_text)
  ensure
    Game::Config.instance_variable_set(:@current, original)
  end
end
