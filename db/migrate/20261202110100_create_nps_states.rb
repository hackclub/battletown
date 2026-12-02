# One row per person for the survey cadence and "on the platform" (feature flag `nps`, app/services/nps/**): when they last answered,
# last dismissed the in-app prompt, were last sent a Slack DM, and when they last used the site.
#
# - Counters only and instants only: no free text, no IP, no device, no path. `last_seen_at` is operational (it is compared with
#   `nps.presence_hours` to decide DM versus in-app prompt), written at most every `nps.presence_write_minutes`, set to NULL by
#   `bin/rails nps:prune` after `nps.presence_retention_days`, and never exported or shown per person.
# - Created lazily (first page view, answer or dismissal); a missing row means "never closed, never seen".
# - ON DELETE CASCADE: deleting a person (Privacy::Deleter) deletes their row with them.
class CreateNpsStates < ActiveRecord::Migration[8.1]
  def change
    create_table :nps_states do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.datetime :last_answered_at
      t.datetime :last_dismissed_at
      t.integer :dismissals_in_a_row, null: false, default: 0
      t.datetime :last_dm_sent_at
      t.integer :dms_unanswered_in_a_row, null: false, default: 0
      t.datetime :last_seen_at
      t.timestamps null: false
    end
    add_check_constraint :nps_states, "dismissals_in_a_row >= 0", name: "nps_states_dismissals_check"
    add_check_constraint :nps_states, "dms_unanswered_in_a_row >= 0", name: "nps_states_dms_unanswered_check"
  end
end
