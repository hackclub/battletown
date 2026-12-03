# The player's own daily goal (the daily-goal streak, see Game::DailyGoals). One row per change: from `personal_goal_starts_on` (a local date of
# the player's, always the day after the change was saved, so a change never moves today's goalposts or a day already played) the goal is
# `personal_goal_minutes`. The goal on a date is the row with the latest start on or before it, or streaks.goal_minutes when there is none. A
# personal tracker only: nothing is awarded on it (the merch track stays on the game's goal). Deleted with the user (ON DELETE CASCADE, GDPR
# erasure). Both columns are named `personal_goal_*` so filter_parameters (:personal_goal) hides their values in the SQL log's binds.
class CreateDailyGoals < ActiveRecord::Migration[8.1]
  def change
    create_table :daily_goals do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.date :personal_goal_starts_on, null: false
      t.integer :personal_goal_minutes, null: false
      t.timestamps
    end

    add_index :daily_goals, [ :user_id, :personal_goal_starts_on ], unique: true
    add_check_constraint :daily_goals, "personal_goal_minutes >= 1 AND personal_goal_minutes <= 1440", name: "daily_goals_minutes_check"
  end
end
