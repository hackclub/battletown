# The outbox of the push of approved ships to Battletown's YSWS submission base (feature flag `unified_airtable`, app/services/unified_ysws/push.rb):
# one row per approved ship that is waiting to be created, or was, as a new row in that base's "YSWS Project Submission" table (whose automation
# copies it into the Unified YSWS Projects DB).
#
# Holds no person and no text: no name, email, birthday, address, description or URL. The Airtable row is built at push time from the ship and from
# Hack Club Auth (read with the player's stored sign-in token) and lives only in that request. `last_error_code` is a short allowlisted code (never a
# message or a response body). One row per ship (unique), so a replayed approval event never queues a ship twice; one row per Airtable record.
# Deleted with the ship (ON DELETE CASCADE), and so with the project and the person: a deleted person's ship is never sent later. Additive only.
class CreateUnifiedAirtablePushes < ActiveRecord::Migration[8.1]
  def change
    create_table :unified_airtable_pushes do |t|
      t.references :ship, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.string :status, null: false, default: "pending"
      t.integer :attempts, null: false, default: 0
      t.datetime :next_attempt_at, null: false
      # Set (and committed) just before a create request and cleared on any definite answer: a row that still has it was maybe created, so it is
      # looked up in Airtable by its "Battletown Ship ID" (read only) before it is ever created again.
      t.datetime :in_flight_at
      # When a create request was FIRST sent for this ship. Never cleared (not by a person settling the row, not by a review or a skip): a row
      # that has it is always looked up by its exact "Battletown Ship ID" before any create, so a retry can never make a second row.
      t.datetime :create_attempted_at
      # Requests for this ship that Airtable refused as a whole (a 4xx), in a row, and when that streak began. After `quarantine_after` of them,
      # while other ships went through meanwhile, the ship goes to a person (refused_422) instead of blocking the queue; reset by any success.
      t.integer :refusals, null: false, default: 0
      t.datetime :first_refused_at
      # When the row first had to wait for the player to sign in again (status awaiting_signin); a person looks at it after the configured days.
      t.datetime :awaiting_since
      t.string :airtable_record_id, limit: 20
      t.string :last_error_code, limit: 40
      t.datetime :pushed_at
      t.timestamps null: false
    end
    add_index :unified_airtable_pushes, %i[status next_attempt_at]
    add_index :unified_airtable_pushes, :airtable_record_id, unique: true, where: "airtable_record_id IS NOT NULL"
    add_check_constraint :unified_airtable_pushes, "status IN ('pending', 'pushed', 'failed', 'skipped', 'needs_review', 'awaiting_signin')",
                         name: "unified_airtable_pushes_status_check"
    add_check_constraint :unified_airtable_pushes, "attempts >= 0 AND attempts <= 10", name: "unified_airtable_pushes_attempts_check"
    add_check_constraint :unified_airtable_pushes, "refusals >= 0 AND refusals <= 100 AND (refusals = 0) = (first_refused_at IS NULL)", name: "unified_airtable_pushes_refusals_check"
    add_check_constraint :unified_airtable_pushes, "last_error_code IS NULL OR last_error_code ~ '^[a-z0-9_]{1,40}$'", name: "unified_airtable_pushes_error_code_check"
    add_check_constraint :unified_airtable_pushes, "airtable_record_id IS NULL OR airtable_record_id ~ '^rec[A-Za-z0-9]{14}$'", name: "unified_airtable_pushes_record_id_check"
    # A row a person settled by looking in Airtable is pushed without a record id, so only the time is tied to the status.
    add_check_constraint :unified_airtable_pushes, "(status = 'pushed') = (pushed_at IS NOT NULL)", name: "unified_airtable_pushes_pushed_check"
    add_check_constraint :unified_airtable_pushes, "(status = 'awaiting_signin') <= (awaiting_since IS NOT NULL)", name: "unified_airtable_pushes_awaiting_check"
  end
end
