# The outbox of the push of approved ships to the Unified YSWS Projects DB (feature flag `unified_airtable`, app/services/unified_ysws/push.rb):
# one row per approved ship that is waiting to be created, or was, as a new row in that base's "Approved Projects" table.
#
# Holds no person and no text: no email, no name, no description, no URL. The Airtable row is rebuilt from the ship, its project and its user at
# push time. `last_error_code` is a short allowlisted code (never a message or a response body). One row per ship (unique), so a replayed approval
# event never queues a ship twice. Deleted with the ship (ON DELETE CASCADE), and so with the project and the person. Additive only.
class CreateUnifiedAirtablePushes < ActiveRecord::Migration[8.1]
  def change
    create_table :unified_airtable_pushes do |t|
      t.references :ship, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.string :status, null: false, default: "pending"
      t.integer :attempts, null: false, default: 0
      t.datetime :next_attempt_at, null: false
      # Set (and committed) just before a create request and cleared on any definite answer: a row that still has it was maybe created, so it is
      # looked up in Airtable (read only) before it is ever created again.
      t.datetime :in_flight_at
      t.string :airtable_record_id, limit: 20
      t.string :last_error_code, limit: 40
      t.datetime :pushed_at
      t.timestamps null: false
    end
    add_index :unified_airtable_pushes, %i[status next_attempt_at]
    add_check_constraint :unified_airtable_pushes, "status IN ('pending', 'pushed', 'failed', 'skipped', 'needs_review')", name: "unified_airtable_pushes_status_check"
    add_check_constraint :unified_airtable_pushes, "attempts >= 0 AND attempts <= 10", name: "unified_airtable_pushes_attempts_check"
    add_check_constraint :unified_airtable_pushes, "last_error_code IS NULL OR last_error_code ~ '^[a-z0-9_]{1,40}$'", name: "unified_airtable_pushes_error_code_check"
    add_check_constraint :unified_airtable_pushes, "airtable_record_id IS NULL OR airtable_record_id ~ '^rec[A-Za-z0-9]{14}$'", name: "unified_airtable_pushes_record_id_check"
    # A row a person settled by looking in Airtable is pushed without a record id, so only the time is tied to the status.
    add_check_constraint :unified_airtable_pushes, "(status = 'pushed') = (pushed_at IS NOT NULL)", name: "unified_airtable_pushes_pushed_check"
  end
end
