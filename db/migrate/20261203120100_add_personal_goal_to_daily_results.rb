# The player's own daily goal on each settled day (Game::Settle writes both from now on): the goal that was in effect that day, in minutes,
# and the personal daily-goal streak after it. Nullable and not backfilled: a row settled before players could choose a goal had the game's
# goal (streaks.goal_minutes), so NULL means exactly that, and its personal streak is its goal_streak (DailyResult#streak_state). Rows stay
# immutable: nothing here rewrites a settled day.
class AddPersonalGoalToDailyResults < ActiveRecord::Migration[8.1]
  def change
    add_column :daily_results, :personal_goal_minutes, :integer
    add_column :daily_results, :personal_goal_streak, :integer
    add_check_constraint :daily_results, "personal_goal_minutes IS NULL OR (personal_goal_minutes >= 1 AND personal_goal_minutes <= 1440)",
                         name: "daily_results_personal_goal_minutes_check"
    add_check_constraint :daily_results, "personal_goal_streak IS NULL OR personal_goal_streak >= 0", name: "daily_results_personal_goal_streak_check"
  end
end
