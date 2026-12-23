# Changes needed never costs a player their hours, even when the ship's boss had already fallen:
# - `boss_counted`: a changes-needed ship whose boss was already defeated when it was sent back. It stays in that boss's damage and slayer credit
#   (a defeat is never undone), while its hours are free to ship again.
# - `boss_hit_seconds`: on the new ship, the seconds of its window that already hit a boss on an earlier ship. Frozen at submit. Those seconds deal
#   no damage again, so one coded hour never hits two bosses.
class AddBossHitColumnsToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :boss_counted, :boolean, default: false, null: false
    add_column :ships, :boss_hit_seconds, :integer, default: 0, null: false
    add_check_constraint :ships, "boss_hit_seconds >= 0", name: "ships_boss_hit_seconds_check"
    add_check_constraint :ships, "NOT boss_counted OR status::text = 'changes_needed'", name: "ships_boss_counted_check"
  end
end
