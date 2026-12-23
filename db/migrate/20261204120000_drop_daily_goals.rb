# The player's daily goal is their pace (users.pace_minutes, chosen in onboarding: "How long can you code each day?"), not a separate number, so the
# daily_goals table (one row per change of that separate goal, #134) goes. It was never written in production (0 rows when dropped). Reversible: the
# table comes back empty. daily_results.personal_goal_minutes / personal_goal_streak stay: Game::Settle now stores the pace in effect on each settled day there.
class DropDailyGoals < ActiveRecord::Migration[8.1]
  def change
    drop_table :daily_goals do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.date :personal_goal_starts_on, null: false
      t.integer :personal_goal_minutes, null: false
      t.timestamps
      t.index [ :user_id, :personal_goal_starts_on ], unique: true
      t.check_constraint "personal_goal_minutes >= 1 AND personal_goal_minutes <= 1440", name: "daily_goals_minutes_check"
    end
  end
end
