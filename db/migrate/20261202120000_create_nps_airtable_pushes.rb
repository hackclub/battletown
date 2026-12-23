# The outbox of the survey's push to Airtable (feature flag `nps_airtable`, app/services/nps/airtable_push.rb): one row per answer that is
# waiting to be created, or was, in the NPS table of the Unified YSWS Projects DB.
#
# Holds no person and no text: not the email, not the answers. The row is rebuilt from the response and its user at push time, so a changed
# address is the one that goes, and the 90 day prune of the free text still decides what is left to send. `last_error_code` is a short
# allowlisted code (never a message). Deleted with the response (ON DELETE CASCADE), and so with the person.
class CreateNpsAirtablePushes < ActiveRecord::Migration[8.1]
  def change
    create_table :nps_airtable_pushes do |t|
      t.references :nps_response, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      # Random hex that becomes the marker inside the row's Tags in Airtable, so a create that may have landed can be found again by a read.
      t.string :push_key, limit: 16, null: false
      t.string :status, null: false, default: "pending"
      t.integer :attempts, null: false, default: 0
      t.datetime :next_attempt_at, null: false
      # Set (and committed) just before a create request and cleared on any definite answer: a row that still has it was maybe created.
      t.datetime :in_flight_at
      t.string :airtable_record_id, limit: 20
      t.string :last_error_code, limit: 40
      t.datetime :sent_at
      t.timestamps null: false
    end
    add_index :nps_airtable_pushes, :push_key, unique: true
    add_index :nps_airtable_pushes, %i[status next_attempt_at]
    add_check_constraint :nps_airtable_pushes, "status IN ('pending', 'sent', 'failed', 'needs_review')", name: "nps_airtable_pushes_status_check"
    add_check_constraint :nps_airtable_pushes, "attempts >= 0 AND attempts <= 10", name: "nps_airtable_pushes_attempts_check"
    add_check_constraint :nps_airtable_pushes, "last_error_code IS NULL OR last_error_code ~ '^[a-z0-9_]{1,40}$'", name: "nps_airtable_pushes_error_code_check"
  end
end
