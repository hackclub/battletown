# The streak cooldown (config/game.yml, streaks.cooldown_hours) needs the INSTANT a day's coding reached the quick mark, which the hours
# ledger (per-day totals) cannot give. day_marks holds it, once per user and local date, written by Hours::Marks during a Hackatime sync.
# daily_results.last_mark_at carries the streak state's "last counted mark" forward from one settled day to the next.
class AddStreakCooldownMarks < ActiveRecord::Migration[8.1]
  def change
    create_table :day_marks do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.date :local_date, null: false
      t.datetime :reached_at, null: false
      t.string :source, null: false
      t.timestamps
      t.index %i[user_id local_date], unique: true
      t.check_constraint "source IN ('heartbeats', 'sync')", name: "day_marks_source_check"
    end
    add_column :daily_results, :last_mark_at, :datetime
  end
end
