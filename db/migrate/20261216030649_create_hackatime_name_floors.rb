# A "counts from" date per person and Hackatime name: another program (the Unified YSWS DB) already approved the same work up to `cutoff_date`, so
# Ships::Window leaves that time out (HackatimeNameFloor, Ships::DoubleClaimFloor). Only an APPROVED record sets one (`approved_at`). Several rows per name are
# fine: the latest cutoff wins. A row belongs to the person and the name, never to one ship. It is never deleted; staff lift it with a reason (`lifted_*`).
#
# `ship_cutoff_changes` is what a cutoff did to ONE waiting ship, so Undo can put each ship back: the ship's hours before any cutoff (`snapshot`), what it
# holds now, and what happened to it (`outcome`).
class CreateHackatimeNameFloors < ActiveRecord::Migration[8.1]
  def change
    create_table :hackatime_name_floors do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :hackatime_project, null: false, limit: 120
      t.date :cutoff_date, null: false
      t.string :cutoff_source, null: false, limit: 20, default: "approved_at"
      t.string :source_record_id, null: false, limit: 40
      t.string :program, limit: 200
      t.decimal :other_hours, precision: 8, scale: 2
      t.datetime :lifted_at
      t.bigint :lifted_by_id # the reviewer who lifted it: a plain id, so deleting a reviewer never deletes the cutoff (the audit row names them too)
      t.string :lifted_reason, limit: 200
      t.jsonb :date_history, null: false, default: [] # [{ "date", "at" }]: every date this row held and since when, so a ship's numbers can be replayed with the cutoff it was submitted under
      t.timestamps
    end
    add_index :hackatime_name_floors, %i[user_id hackatime_project source_record_id], unique: true, name: "index_name_floors_on_person_name_record"
    add_check_constraint :hackatime_name_floors, "cutoff_source IN ('approved_at')", name: "name_floors_source_check"
    add_check_constraint :hackatime_name_floors, "(lifted_at IS NULL) = (lifted_reason IS NULL)", name: "name_floors_lift_check"

    create_table :ship_cutoff_changes do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :ship, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.string :outcome, null: false, limit: 20
      t.integer :seconds_before, null: false
      t.integer :seconds_after, null: false
      t.jsonb :snapshot, null: false, default: {}
      t.datetime :restored_at
      t.timestamps
    end
    add_check_constraint :ship_cutoff_changes, "outcome IN ('recomputed', 'returned', 'empty_pending', 'unreproducible')", name: "ship_cutoff_changes_outcome_check"
  end
end
