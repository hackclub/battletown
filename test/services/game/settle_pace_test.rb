require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/bosses_helper"

# The player's daily goal is their pace (User#daily_goal_minutes). Settling stores the pace in effect on each day (daily_results.personal_goal_minutes) and
# the goal streak against it (personal_goal_streak); goal_met and goal_streak, which the merch track awards on, stay on the game's goal (streaks.goal_minutes).
class Game::SettlePaceTest < ActiveSupport::TestCase
  include CoinsHelper
  include BossesHelper

  NOW = Time.utc(2026, 11, 14, 12)
  TODAY = Date.new(2026, 11, 14)

  setup do
    @user = build_user(created_on: TODAY - 30)
  end

  test "the goal is the pace, else the game's goal" do
    assert_equal 60, @user.daily_goal_minutes
    @user.update_columns(pace_minutes: 30)
    assert_equal 30, @user.daily_goal_minutes
  end

  test "each settled day stores the pace it was settled with, and the goal streak counts against it; goal_met stays on the game's 60 minutes" do
    @user.update_columns(pace_minutes: 30)
    ((TODAY - 3)..(TODAY - 1)).each { |date| add_hours(@user, date, 40 * 60) }
    Game::Settle.call(@user, through: NOW)
    rows = DailyResult.where(user_id: @user.id, local_date: (TODAY - 3)..(TODAY - 1)).chronological
    assert_equal [ 30, 30, 30 ], rows.map(&:personal_goal_minutes)
    assert_equal [ 1, 2, 3 ], rows.map(&:personal_goal_streak)
    assert_equal [ false ] * 3, rows.map(&:goal_met), "the merch track's goal day is the game's 60 minutes, whatever the pace"
    assert_equal [ 0 ] * 3, rows.map(&:goal_streak)
  end

  test "a pace changed later never rewrites a settled day" do
    @user.update_columns(pace_minutes: 30)
    add_hours(@user, TODAY - 1, 40 * 60)
    Game::Settle.call(@user, through: NOW)
    @user.update_columns(pace_minutes: 120)
    Game::Settle.call(@user, through: NOW + 1.day)
    yesterday = DailyResult.find_by!(user_id: @user.id, local_date: TODAY - 1)
    assert_equal [ 30, 1 ], [ yesterday.personal_goal_minutes, yesterday.personal_goal_streak ]
    today = DailyResult.find_by!(user_id: @user.id, local_date: TODAY)
    assert_equal [ 120, 0 ], [ today.personal_goal_minutes, today.personal_goal_streak ]
  end

  test "rows settled before the pace was stored carry their goal streak on" do
    DailyResult.create!(user: @user, local_date: TODAY - 2, raw_seconds: 3600, quick_met: true, goal_met: true, streak_15: 1, goal_streak: 4,
                        freeze_available: true, bonus_bps: 500)
    add_hours(@user, TODAY - 1, 3600)
    Game::Settle.call(@user, through: NOW)
    assert_equal 5, DailyResult.find_by!(user_id: @user.id, local_date: TODAY - 1).personal_goal_streak
  end
end
