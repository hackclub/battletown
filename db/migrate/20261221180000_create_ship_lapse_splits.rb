# What a reviewer decided about one Lapse recording of a ship, by watching it: which stretches (in real tracked seconds, not video seconds) were art,
# coding or ineligible, and which stretches they have watched. `segments` is a JSON array of [start, end, kind] (kind: "art", "code", "off"), `seen` a
# JSON array of [start, end] watched, `afk` the stretches automatic detection found idle (null until it has run; [] when it found none). AFK shows as
# ineligible until the reviewer paints over it. A recording with no row is all art, the rule for Lapse. The ship's own reviewer_lapse_hours and
# reviewer_lapse_coding_hours stay the ship's totals, rewritten from these rows each time one is saved.
#
# Expand-only: a new table. Old pods never read or write it.
class CreateShipLapseSplits < ActiveRecord::Migration[8.1]
  def change
    create_table :ship_lapse_splits do |t|
      t.references :ship, null: false, foreign_key: { on_delete: :cascade }
      t.string :timelapse_id, null: false
      t.integer :length_seconds, null: false
      t.jsonb :segments, null: false, default: []
      t.jsonb :seen, null: false, default: []
      t.jsonb :afk
      t.timestamps
    end
    add_index :ship_lapse_splits, %i[ship_id timelapse_id], unique: true
    add_check_constraint :ship_lapse_splits, "length_seconds >= 0", name: "ship_lapse_splits_length_check"
  end
end
