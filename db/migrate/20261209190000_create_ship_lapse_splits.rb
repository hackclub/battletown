# What a reviewer decided about one Lapse recording of a ship: how many seconds of it were art and how many were coding; the rest (duration_seconds minus
# the two) was not work. A recording with no row is all art, the rule for Lapse. `duration_seconds` is the recording's tracked time when the reviewer set it.
# The ship's own reviewer_lapse_hours and reviewer_lapse_coding_hours stay the ship's totals, rewritten from these rows each time one is saved.
#
# Expand-only: a new table. Old pods never read or write it.
class CreateShipLapseSplits < ActiveRecord::Migration[8.1]
  def change
    create_table :ship_lapse_splits do |t|
      t.references :ship, null: false, foreign_key: { on_delete: :cascade }
      t.string :timelapse_id, null: false
      t.integer :duration_seconds, null: false
      t.integer :art_seconds, null: false
      t.integer :coding_seconds, null: false
      t.timestamps
    end
    add_index :ship_lapse_splits, %i[ship_id timelapse_id], unique: true
    add_check_constraint :ship_lapse_splits, "duration_seconds >= 0 AND art_seconds >= 0 AND coding_seconds >= 0 AND art_seconds + coding_seconds <= duration_seconds", name: "ship_lapse_splits_parts_check"
  end
end
