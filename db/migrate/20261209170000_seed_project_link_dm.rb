# The project-link DM (Dms::LinkNudge): switched off, with one variant. Buttons: up to three "<project> · <hours>h" buttons (optional, so a player with
# one or two candidates gets fewer) and "None of these". The action ids differ because Slack wants each button's id unique in a message; the candidate
# number is in the value. Plain SQL, so the migration keeps working whatever the models become. Safe to run twice.
class SeedProjectLinkDm < ActiveRecord::Migration[8.1]
  BODY = "Is one of these your Battletown project? Tap it and your hours start counting toward {goal}.".freeze
  BUTTONS = [
    { "label" => "{c1_name} · {c1_hours}h", "kind" => "action", "action_id" => "confirm_1", "value_template" => "0", "style" => "primary", "optional" => true },
    { "label" => "{c2_name} · {c2_hours}h", "kind" => "action", "action_id" => "confirm_2", "value_template" => "1", "optional" => true },
    { "label" => "{c3_name} · {c3_hours}h", "kind" => "action", "action_id" => "confirm_3", "value_template" => "2", "optional" => true },
    { "label" => "None of these", "kind" => "action", "action_id" => "none" }
  ].freeze

  def up
    execute <<~SQL.squish
      INSERT INTO dm_messages (key, name, description, trigger, audience, enabled, cooldown_hours, max_sends_per_user, counts_toward_caps, holdout_percent, created_at, updated_at)
      VALUES ('project_link', 'Project link', 'Offers up to three Hackatime projects the player has coded on lately, one tap links one as their Battletown project.', 'after_sync', 'everyone', FALSE, 72, 3, TRUE, 0, NOW(), NOW())
      ON CONFLICT (key) DO NOTHING
    SQL
    execute <<~SQL.squish
      INSERT INTO dm_variants (dm_message_id, label, body, buttons, weight, active, created_at, updated_at)
      SELECT id, 'default', #{connection.quote(BODY)}, #{connection.quote(BUTTONS.to_json)}::jsonb, 1, TRUE, NOW(), NOW()
      FROM dm_messages WHERE key = 'project_link'
      ON CONFLICT (dm_message_id, label) DO NOTHING
    SQL
  end

  def down
    execute "DELETE FROM dm_messages WHERE key = 'project_link' AND NOT EXISTS (SELECT 1 FROM dm_sends WHERE dm_message_id = dm_messages.id)"
  end
end
