# The DM engine (Dms::Engine): messages with copy variants, one row per offer to a person, a person-level mute, and the `dm` notification kind that
# carries each queued DM through the existing outbox and dispatcher. Every message is created switched off (enabled: false).
#
# The kind allowlists (notifications.kind and notification_preferences.kind) are written out literally, as the earlier kind migrations do, so this
# migration keeps working if the model constant changes later.
#
# dm_sends.notification_id is a plain indexed column, not a foreign key: `notifications:prune` deletes old outbox rows, and the send history
# (clicks, opt-outs, conversions) must outlive them.
class CreateDmEngine < ActiveRecord::Migration[8.1]
  OLD_KINDS = %w[daily_reminder link_question ship_reminder ship_mvp ship_approved ship_rejected returning_nudge nps_prompt order_shipped order_fulfilled
                 order_cancelled order_refunded crew_join_request ship_changes_needed].freeze
  NEW_KINDS = %w[dm].freeze
  CHECKS = { notifications: "notifications_kind_check", notification_preferences: "notification_preferences_kind_check" }.freeze

  def up
    create_table :dm_messages do |t|
      t.string :key, null: false, limit: 60
      t.string :name, null: false, limit: 120
      t.text :description
      t.string :trigger, null: false, limit: 60
      t.string :audience, null: false, default: "everyone", limit: 60
      t.string :preference_kind, limit: 40 # the existing notification kind whose Settings switch also turns this message off (nil: only the mute does)
      t.boolean :enabled, null: false, default: false
      t.integer :cooldown_hours, null: false, default: 0
      t.integer :max_sends_per_user
      t.boolean :counts_toward_caps, null: false, default: true
      t.integer :holdout_percent, null: false, default: 0
      t.datetime :test_started_at
      t.bigint :winner_variant_id
      t.timestamps
    end
    add_index :dm_messages, :key, unique: true
    add_check_constraint :dm_messages, "holdout_percent BETWEEN 0 AND 100", name: "dm_messages_holdout_percent_check"

    create_table :dm_variants do |t|
      t.references :dm_message, null: false, foreign_key: { on_delete: :cascade }
      t.string :label, null: false, limit: 60
      t.text :body, null: false
      t.jsonb :buttons, null: false, default: []
      t.jsonb :gifs, null: false, default: [] # the pool for this wording: [{"url", "alt"}], one picked per send (Dms::Gifs)
      t.integer :weight, null: false, default: 1
      t.boolean :active, null: false, default: true
      t.timestamps
    end
    add_index :dm_variants, %i[dm_message_id label], unique: true
    add_foreign_key :dm_messages, :dm_variants, column: :winner_variant_id, on_delete: :nullify

    create_table :dm_sends do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :dm_message, null: false, foreign_key: true, index: false
      t.references :dm_variant, foreign_key: { on_delete: :nullify }
      t.string :subject_key, null: false, limit: 100
      t.boolean :holdout, null: false, default: false
      t.string :status, null: false, default: "queued", limit: 20
      t.string :skip_reason, limit: 40
      t.string :token, null: false, limit: 64
      t.jsonb :vars, null: false, default: {}
      t.bigint :notification_id
      t.string :slack_channel, limit: 40
      t.string :slack_ts, limit: 40
      t.string :gif_url, limit: 500 # the GIF picked for this send, kept so the log and the A/B numbers can see which one went out
      t.datetime :sent_at
      t.integer :clicks, null: false, default: 0
      t.datetime :clicked_at
      t.datetime :acted_at
      t.string :action, limit: 60
      t.datetime :opted_out_at
      t.datetime :converted_at
      t.boolean :test, null: false, default: false
      t.timestamps
    end
    add_index :dm_sends, :token, unique: true
    add_index :dm_sends, %i[user_id sent_at]
    add_index :dm_sends, %i[dm_message_id created_at]
    add_index :dm_sends, :notification_id
    add_index :dm_sends, %i[user_id dm_message_id subject_key], unique: true, name: "index_dm_sends_one_offer_per_subject"
    add_check_constraint :dm_sends, "status IN ('held_out', 'queued', 'sent', 'skipped', 'failed')", name: "dm_sends_status_check"

    add_column :users, :dm_muted_at, :datetime
    replace_checks(OLD_KINDS + NEW_KINDS)
  end

  def down
    CHECKS.each_key { |table| execute "DELETE FROM #{table} WHERE kind IN (#{NEW_KINDS.map { |kind| "'#{kind}'" }.join(', ')})" }
    replace_checks(OLD_KINDS)
    remove_column :users, :dm_muted_at
    drop_table :dm_sends
    remove_foreign_key :dm_messages, column: :winner_variant_id
    drop_table :dm_variants
    drop_table :dm_messages
  end

  private

  def replace_checks(kinds)
    CHECKS.each do |table, name|
      remove_check_constraint table, name: name
      add_check_constraint table, "kind IN (#{kinds.map { |kind| "'#{kind}'" }.join(', ')})", name: name
    end
  end
end
