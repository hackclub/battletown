# Staged NPS timing (docs/nps-timing-plan-2026-12-15.md): an ask opens when a player reaches a stage, and each stage is asked once per player
# (unique on user and stage). `closed_at` and `outcome` are set together when the ask ends: answered, dismissed (one "Not now"), moot (a "stuck"
# ask whose player shipped) or expired (a "closing" ask the program outlived). Also four snapshot columns on every new answer (`stage` is
# only set when an ask was open). Nothing here is sent to Airtable.
class AddNpsAsks < ActiveRecord::Migration[8.1]
  def change
    create_table :nps_asks, if_not_exists: true do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :stage, null: false
      t.datetime :opened_at, null: false
      t.datetime :closed_at
      t.string :outcome
      t.timestamps
      t.index %i[user_id stage], unique: true
      t.index :user_id, where: "closed_at IS NULL", name: "index_nps_asks_open_on_user_id"
      t.check_constraint "stage IN ('played', 'stuck', 'closing')", name: "nps_asks_stage_check"
      t.check_constraint "outcome IS NULL OR outcome IN ('answered', 'dismissed', 'moot', 'expired')", name: "nps_asks_outcome_check"
      t.check_constraint "(closed_at IS NULL) = (outcome IS NULL)", name: "nps_asks_closed_with_outcome_check"
    end

    add_column :nps_responses, :stage, :string, if_not_exists: true
    add_column :nps_responses, :counted_seconds, :integer, if_not_exists: true
    add_column :nps_responses, :ships_submitted, :integer, if_not_exists: true
    add_column :nps_responses, :days_since_onboarding, :integer, if_not_exists: true
  end
end
