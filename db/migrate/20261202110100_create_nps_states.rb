# One row per person for the survey cadence (feature flag `nps`, app/services/nps/**): when they last answered and when they last sent
# the in-app prompt (Orpheus) away. The survey is in-app only (the Slack DM was removed 2026-12-02), so nothing records when someone was
# last on the site or what was sent to Slack.
#
# - Counters only and instants only: no free text, no IP, no device, no path.
# - Created lazily (first answer or dismissal); a missing row means "never closed".
# - ON DELETE CASCADE: deleting a person (Privacy::Deleter) deletes their row with them.
class CreateNpsStates < ActiveRecord::Migration[8.1]
  def change
    create_table :nps_states do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.datetime :last_answered_at
      t.datetime :last_dismissed_at
      t.integer :dismissals_in_a_row, null: false, default: 0
      t.timestamps null: false
    end
    add_check_constraint :nps_states, "dismissals_in_a_row >= 0", name: "nps_states_dismissals_check"
  end
end
