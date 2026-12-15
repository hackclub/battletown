# A "counts from" date per person and Hackatime name: another program (the Unified YSWS DB) already counted the time up to `cutoff_date` for the same
# work, so Ships::Window leaves it out (HackatimeNameFloor, Ships::DoubleClaimFloor). Several rows per name are fine: the latest cutoff wins. A row is never
# deleted; staff lift it with a reason (`lifted_*`). `snapshot` keeps the waiting ship's hours as they were before the cutoff, so a lift can put them back.
class CreateHackatimeNameFloors < ActiveRecord::Migration[8.1]
  def change
    create_table :hackatime_name_floors do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :hackatime_project, null: false, limit: 120
      t.date :cutoff_date, null: false
      t.string :cutoff_source, null: false, limit: 20
      t.string :source_record_id, null: false, limit: 40
      t.string :program, limit: 200
      t.decimal :other_hours, precision: 8, scale: 2
      t.references :ship, foreign_key: { on_delete: :cascade }
      t.integer :seconds_before
      t.integer :seconds_after
      t.jsonb :snapshot, null: false, default: {}
      t.datetime :lifted_at
      t.bigint :lifted_by_id # the reviewer who lifted it: a plain id, so deleting a reviewer never deletes the cutoff (the audit row names them too)
      t.string :lifted_reason, limit: 200
      t.timestamps
    end
    add_index :hackatime_name_floors, %i[user_id hackatime_project source_record_id], unique: true, name: "index_name_floors_on_person_name_record"
    add_check_constraint :hackatime_name_floors, "cutoff_source IN ('approved_at', 'created_at')", name: "name_floors_source_check"
    add_check_constraint :hackatime_name_floors, "(lifted_at IS NULL) = (lifted_reason IS NULL)", name: "name_floors_lift_check"
  end
end
