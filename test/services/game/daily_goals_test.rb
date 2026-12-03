require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/bosses_helper"

# The player's own daily goal (Game::DailyGoals) and how settling uses it: forward only, inside the configured bounds, each settled day keeping its own goal,
# and the merch track's goal days staying on the game's goal whatever the player chose.
class Game::DailyGoalsTest < ActiveSupport::TestCase
  include CoinsHelper
  include BossesHelper

  NOW = Time.utc(2026, 11, 14, 12)
  TODAY = Date.new(2026, 11, 14)

  setup do
    @user = build_user(created_on: TODAY - 30)
    @config = Game::Config.current
  end

  test "everyone starts on the game's goal" do
    goals = Game::DailyGoals.for(@user)
    assert_equal 60, goals.minutes_on(TODAY)
    assert_equal 3600, goals.seconds_on(TODAY)
    assert_nil goals.upcoming(after: TODAY)
  end

  test "a change starts on the player's next local date, never today or before" do
    change = Game::DailyGoals.change(@user, "30", now: NOW)
    assert change.ok
    assert_equal TODAY + 1, change.starts_on
    goals = Game::DailyGoals.for(@user)
    assert_equal 60, goals.minutes_on(TODAY)
    assert_equal 60, goals.minutes_on(TODAY - 5)
    assert_equal 30, goals.minutes_on(TODAY + 1)
    assert_equal Game::DailyGoals::Upcoming.new(starts_on: TODAY + 1, minutes: 30), goals.upcoming(after: TODAY)
  end

  test "next local date in the player's own zone" do
    @user.update_columns(time_zone: "Pacific/Kiritimati") # UTC+14: already the 15th at noon UTC on the 14th
    assert_equal TODAY + 2, Game::DailyGoals.change(@user, 45, now: NOW).starts_on
  end

  test "bounds come from config: a whole number from goal_minutes_min to goal_minutes_max" do
    assert_equal [ 15, 480 ], [ @config.goal_minutes_min, @config.goal_minutes_max ]
    [ "15", "480", 90, " 120 " ].each { |ok| assert Game::DailyGoals.change(@user, ok, now: NOW).ok, ok.inspect }
    [ "14", "481", "0", "-30", "30.5", "abc", "", nil, "1e2", "0x1e" ].each do |bad|
      change = Game::DailyGoals.change(@user, bad, now: NOW)
      assert_not change.ok, bad.inspect
      assert_equal "Pick a whole number of minutes from 15 to 480.", change.error
    end
    assert_equal 120, Game::DailyGoals.for(@user).minutes_on(TODAY + 1), "a refused change leaves the last good one"
  end

  test "changing again the same day replaces tomorrow's goal, and a change for a later date (a move west) is dropped" do
    DailyGoal.create!(user: @user, personal_goal_starts_on: TODAY + 3, personal_goal_minutes: 200)
    Game::DailyGoals.change(@user, 30, now: NOW)
    Game::DailyGoals.change(@user, 45, now: NOW)
    assert_equal [ [ TODAY + 1, 45 ] ], DailyGoal.where(user_id: @user.id).order(:personal_goal_starts_on).pluck(:personal_goal_starts_on, :personal_goal_minutes)
  end

  test "upcoming says nothing when tomorrow's goal is the same as today's" do
    Game::DailyGoals.change(@user, 60, now: NOW)
    assert_nil Game::DailyGoals.for(@user).upcoming(after: TODAY)
  end

  test "the config refuses bounds that do not hold the default goal or presets outside them" do
    raw = Rails.application.config_for(:game).deep_dup
    raw[:streaks][:goal_minutes_min] = 90
    assert_raises(ArgumentError) { Game::Config.from_hash(raw) }
    raw = Rails.application.config_for(:game).deep_dup
    raw[:streaks][:goal_minutes_max] = 2000
    assert_raises(ArgumentError) { Game::Config.from_hash(raw) }
    raw = Rails.application.config_for(:game).deep_dup
    raw[:streaks][:goal_minutes_presets] = [ 10, 30 ]
    assert_raises(ArgumentError) { Game::Config.from_hash(raw) }
  end

  # --- settling ---

  test "each settled day keeps the goal it had, the personal streak counts against it, and goal_met stays on the game's goal" do
    first = TODAY - 4
    (first..(TODAY - 1)).each { |date| add_hours(@user, date, 40 * 60) }
    DailyGoal.create!(user: @user, personal_goal_starts_on: TODAY - 2, personal_goal_minutes: 30) # saved on the 11th: the 12th onwards
    Game::Settle.call(@user, through: NOW)

    rows = DailyResult.where(user_id: @user.id, local_date: first..(TODAY - 1)).chronological
    assert_equal [ 60, 60, 30, 30 ], rows.map(&:personal_goal_minutes)
    assert_equal [ 0, 0, 1, 2 ], rows.map(&:personal_goal_streak)
    assert_equal [ false ] * 4, rows.map(&:goal_met), "the merch track's goal day is the game's 60 minutes, whatever the player chose"
    assert_equal [ 0 ] * 4, rows.map(&:goal_streak)
  end

  test "a goal saved after a day settled never changes that day" do
    add_hours(@user, TODAY - 1, 40 * 60)
    Game::Settle.call(@user, through: NOW)
    Game::DailyGoals.change(@user, 15, now: NOW)
    row = DailyResult.find_by!(user_id: @user.id, local_date: TODAY - 1)
    assert_equal [ 60, 0 ], [ row.personal_goal_minutes, row.personal_goal_streak ]
  end

  test "rows settled before players could choose carry their goal streak into the personal one" do
    DailyResult.create!(user: @user, local_date: TODAY - 2, raw_seconds: 3600, quick_met: true, goal_met: true, streak_15: 1, goal_streak: 4,
                        freeze_available: true, bonus_bps: 500)
    add_hours(@user, TODAY - 1, 3600)
    Game::Settle.call(@user, through: NOW)
    assert_equal 5, DailyResult.find_by!(user_id: @user.id, local_date: TODAY - 1).personal_goal_streak
    assert_equal 5, Dashboard::Streaks.call(user: @user, today: TODAY).best_own
  end
end
