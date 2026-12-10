# The two later steps of the ship ladder (Dms::Pacing::ShipLadder), as messages of their own so each has its own numbers, holdout and wording: the last call
# (about half an hour left at the full coin rate) and the "it's costing" line (the rate has started to fall). Step one is the existing "ship_reminder_dm".
# Both are critical-lane messages, switched OFF; while one is off its step is sent with the step-one wording. The copy is a draft in Battletown's voice
# that Armand edits in admin. Plain SQL, so the migration keeps working whatever the models become. Safe to run twice.
class SeedShipLadderDms < ActiveRecord::Migration[8.1]
  SHIP_BUTTON = [ { "label" => "Ship it", "kind" => "link", "url_template" => "{ship_url}", "style" => "primary" } ].freeze

  MESSAGES = [
    { key: "ship_last_call", name: "Ship last call",
      description: "Step two of the ship ladder: the player is within about half an hour of coding of where the coin rate starts to fall. Critical lane: no daily budget. Replaces step one's message.",
      variants: [ [ "plain", "About {left_text} of coding left at the full rate on {project}. {ready_text} is ready, about {coins_text} coins at the full rate.{commit_note}" ] ] },
    { key: "ship_costing", name: "Ship: it's costing",
      description: "Step three of the ship ladder: the player is past where the coin rate falls and has not shipped. A plain fact, once per ship. Critical lane.",
      variants: [ [ "plain", "{project} is past {line_text} since your last ship, so each extra hour now pays fewer coins (down to {floor_rate} an hour, not {full_rate}). Shipping now stops it.{commit_note}" ] ] }
  ].freeze

  def up
    MESSAGES.each do |message|
      execute <<~SQL.squish
        INSERT INTO dm_messages (key, name, description, trigger, audience, preference_kind, enabled, cooldown_hours, counts_toward_caps, holdout_percent, lane, created_at, updated_at)
        VALUES (#{connection.quote(message[:key])}, #{connection.quote(message[:name])}, #{connection.quote(message[:description])}, 'after_sync', 'everyone', 'ship_reminder', FALSE, 0, FALSE, 0, 'critical', NOW(), NOW())
        ON CONFLICT (key) DO NOTHING
      SQL
      message[:variants].each do |label, body|
        execute <<~SQL.squish
          INSERT INTO dm_variants (dm_message_id, label, body, buttons, weight, active, created_at, updated_at)
          SELECT id, #{connection.quote(label)}, #{connection.quote(body)}, #{connection.quote(SHIP_BUTTON.to_json)}::jsonb, 1, TRUE, NOW(), NOW()
          FROM dm_messages WHERE key = #{connection.quote(message[:key])}
          ON CONFLICT (dm_message_id, label) DO NOTHING
        SQL
      end
    end
  end

  def down
    MESSAGES.each do |message|
      execute "DELETE FROM dm_messages WHERE key = #{connection.quote(message[:key])} AND NOT EXISTS (SELECT 1 FROM dm_sends WHERE dm_message_id = dm_messages.id)"
    end
  end
end
