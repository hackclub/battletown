# The intro DM (Dms::Intro): switched off, with one variant. The wording of the first sentence is Armand's; the rest is a draft to edit in admin.
# Plain SQL, so the migration keeps working whatever the models become. Safe to run twice.
class SeedIntroDm < ActiveRecord::Migration[8.1]
  BODY = "Hi there, I'll message you here to help you stay on track to get your *{prize}*. If you'd rather I didn't, tap Unsubscribe below.".freeze
  BUTTONS = [ { "label" => "Unsubscribe", "kind" => "action", "action_id" => "unsubscribe" } ].freeze

  def up
    execute <<~SQL.squish
      INSERT INTO dm_messages (key, name, description, trigger, audience, enabled, cooldown_hours, max_sends_per_user, counts_toward_caps, holdout_percent, created_at, updated_at)
      VALUES ('intro', 'Intro', 'Sent once at sign-up, before any other engine DM. Carries the Unsubscribe button.', 'event:onboarding_completed', 'everyone', FALSE, 0, 1, FALSE, 0, NOW(), NOW())
      ON CONFLICT (key) DO NOTHING
    SQL
    execute <<~SQL.squish
      INSERT INTO dm_variants (dm_message_id, label, body, buttons, weight, active, created_at, updated_at)
      SELECT id, 'default', #{connection.quote(BODY)}, #{connection.quote(BUTTONS.to_json)}::jsonb, 1, TRUE, NOW(), NOW()
      FROM dm_messages WHERE key = 'intro'
      ON CONFLICT (dm_message_id, label) DO NOTHING
    SQL
  end

  def down
    execute "DELETE FROM dm_messages WHERE key = 'intro' AND NOT EXISTS (SELECT 1 FROM dm_sends WHERE dm_message_id = dm_messages.id)"
  end
end
