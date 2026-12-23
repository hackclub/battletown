# The getting-started DM (Dms::GettingStarted): a branching conversation for a player who connected Hackatime and has never had any coding time. Seeded OFF.
# This row is only the opening message (its text and its three buttons' labels are edited in /admin/messages); every later step lives in code. Plain SQL, safe to run twice.
class SeedGettingStartedDm < ActiveRecord::Migration[8.1]
  KEY = "getting_started".freeze
  BODY = "haii!! you signed up for battletown but it looks like you haven't started coding yet, what's up? :)".freeze
  DESCRIPTION = "For a player who connected Hackatime over a day ago and has had no time from it at all (the audience of the plugin setup message, which it replaces while it is on). " \
                "One message, sent once ever: each button edits it in place to the next step, and \"Check if it works\" looks at their real Hackatime time. " \
                "Only this opening text and its buttons' labels are edited here; the later steps are in the code (Dms::GettingStarted).".freeze
  BUTTONS = [
    { "label" => "I need help setting up Hackatime", "kind" => "action", "action_id" => "go_1", "value_template" => "ht" },
    { "label" => "I don't know what to work on", "kind" => "action", "action_id" => "go_2", "value_template" => "idea" },
    { "label" => "I need help with something else", "kind" => "action", "action_id" => "go_3", "value_template" => "other" }
  ].freeze

  def up
    execute <<~SQL.squish
      INSERT INTO dm_messages (key, name, description, trigger, audience, enabled, cooldown_hours, max_sends_per_user, counts_toward_caps, holdout_percent, lane, created_at, updated_at)
      VALUES (#{connection.quote(KEY)}, 'Getting started', #{connection.quote(DESCRIPTION)}, 'after_sync', 'players', FALSE, 0, 1, TRUE, 0, 'comfort', NOW(), NOW())
      ON CONFLICT (key) DO NOTHING
    SQL
    execute <<~SQL.squish
      INSERT INTO dm_variants (dm_message_id, label, body, buttons, gifs, weight, active, created_at, updated_at)
      SELECT id, 'default', #{connection.quote(BODY)}, #{connection.quote(BUTTONS.to_json)}::jsonb, '[]'::jsonb, 1, TRUE, NOW(), NOW()
      FROM dm_messages WHERE key = #{connection.quote(KEY)}
      ON CONFLICT (dm_message_id, label) DO NOTHING
    SQL
  end

  def down
    execute "DELETE FROM dm_messages WHERE key = #{connection.quote(KEY)} AND NOT EXISTS (SELECT 1 FROM dm_sends WHERE dm_message_id = dm_messages.id)"
  end
end
