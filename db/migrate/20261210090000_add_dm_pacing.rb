# The DM pacing system (Dms::Pacing, docs/dm-pacing-proposal-2026-12-09.md): each message belongs to a lane (critical, comfort or delight), a sent message can
# be retired (its buttons stripped and its text turned into a one-line result), a delight that rides inside another message points at it, a player can choose
# "Only coin and streak alerts", and every run of the decider leaves one row saying what it considered and why it sent or held back (dm_decisions).
#
# The lane of the messages that exist is filled in by key, in plain SQL, so this migration keeps working whatever the models become. `counts_toward_caps`
# stays (nothing reads it any more: Dms::Pacing replaced the old global caps) so this change drops no data.
class AddDmPacing < ActiveRecord::Migration[8.1]
  def up
    add_column :dm_messages, :lane, :string, limit: 10, null: false, default: "comfort"
    add_check_constraint :dm_messages, "lane IN ('critical', 'comfort', 'delight')", name: "dm_messages_lane_check"
    execute "UPDATE dm_messages SET lane = 'critical' WHERE key IN ('ship_reminder_dm', 'streak_saver')"
    execute "UPDATE dm_messages SET lane = 'delight' WHERE key IN ('cheer', 'milestone_first_session', 'milestone_halfway', 'intro')"
    # The ladder's steps are told apart by their subject key (one per step), and the pacing rules space the messages, so the old per-message cooldown no longer applies.
    execute "UPDATE dm_messages SET cooldown_hours = 0 WHERE key IN ('ship_reminder_dm', 'streak_saver')"

    add_column :dm_sends, :retired_at, :datetime
    add_column :dm_sends, :last_edited_at, :datetime
    add_column :dm_sends, :host_send_id, :bigint
    add_index :dm_sends, :host_send_id, where: "host_send_id IS NOT NULL"
    add_index :dm_sends, %i[user_id slack_ts], where: "slack_ts IS NOT NULL AND retired_at IS NULL", name: "index_dm_sends_live_cards"

    add_column :users, :dm_critical_only_at, :datetime

    create_table :dm_decisions do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.datetime :ran_at, null: false
      t.string :trigger, null: false, limit: 12
      t.string :level, null: false, limit: 16, default: "normal"
      t.string :winner_key, limit: 60
      t.string :winner_lane, limit: 10
      t.bigint :send_id
      t.jsonb :candidates, null: false, default: []
      t.jsonb :suppressed, null: false, default: []
      t.jsonb :state, null: false, default: {}
      t.boolean :swallowed_critical, null: false, default: false
      t.datetime :created_at, null: false
    end
    add_index :dm_decisions, %i[user_id ran_at]
    add_index :dm_decisions, :ran_at
    add_index :dm_decisions, :ran_at, where: "swallowed_critical", name: "index_dm_decisions_swallowed"
  end

  def down
    drop_table :dm_decisions
    remove_column :users, :dm_critical_only_at
    remove_index :dm_sends, name: "index_dm_sends_live_cards"
    remove_index :dm_sends, :host_send_id
    remove_column :dm_sends, :host_send_id
    remove_column :dm_sends, :last_edited_at
    remove_column :dm_sends, :retired_at
    remove_check_constraint :dm_messages, name: "dm_messages_lane_check"
    remove_column :dm_messages, :lane
  end
end
