# Days of a Hackatime name that another program already counted, as a date RANGE (HackatimeNameRange): a record in the Unified YSWS DB, from the same person, that
# names the Hackatime project with the dates it covered ("Hackatime Projects: name 10/12/2026-10/18/2026"). Ships::Window leaves those days out of what a project
# can ship (flag `trim_shipped_elsewhere`), so the player is never shown time that cannot count. Kept apart from hackatime_name_floors, whose readers all take
# "the latest cutoff": a range removes days in the middle, not everything before a date.
#
# The same migration lets a floor come from Cupid's approval date (`cupid_reviewed`).
class CreateHackatimeNameRanges < ActiveRecord::Migration[8.1]
  def up
    create_table :hackatime_name_ranges do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :hackatime_project, null: false, limit: 120
      t.date :from_date, null: false
      t.date :to_date, null: false
      t.string :source_record_id, null: false, limit: 40
      t.string :program, limit: 200
      t.decimal :other_hours, precision: 8, scale: 2
      t.datetime :lifted_at
      t.timestamps
    end
    add_index :hackatime_name_ranges, %i[user_id hackatime_project source_record_id from_date], unique: true, name: "index_name_ranges_on_person_name_record_from"
    add_check_constraint :hackatime_name_ranges, "from_date <= to_date", name: "name_ranges_order_check"

    remove_check_constraint :hackatime_name_floors, name: "name_floors_source_check"
    add_check_constraint :hackatime_name_floors, "cutoff_source IN ('approved_at', 'cupid_reviewed')", name: "name_floors_source_check"
  end

  def down
    drop_table :hackatime_name_ranges
    remove_check_constraint :hackatime_name_floors, name: "name_floors_source_check"
    add_check_constraint :hackatime_name_floors, "cutoff_source IN ('approved_at')", name: "name_floors_source_check"
  end
end
