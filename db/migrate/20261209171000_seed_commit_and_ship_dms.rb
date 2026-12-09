# The commit and ship reminder DMs (Dms::CommitShipReminder): both switched off, two variants each. Turning "ship_reminder_dm" on also retires the old
# hours-based ship reminder (Notifications::ShipReminders). Plain SQL, so the migration keeps working whatever the models become. Safe to run twice.
class SeedCommitAndShipDms < ActiveRecord::Migration[8.1]
  COMMIT_BUTTON = [ { "label" => "Commit now", "kind" => "link", "url_template" => "{commit_url}", "style" => "primary" } ].freeze
  SHIP_BUTTON = [ { "label" => "Ship it", "kind" => "link", "url_template" => "{ship_url}", "style" => "primary" } ].freeze

  MESSAGES = [
    { key: "commit_reminder", name: "Commit reminder", cooldown: 6, buttons: COMMIT_BUTTON, counts_toward_caps: true,
      description: "After a sync, when the dashboard would say 'Time to commit your work' (over an hour uncommitted). Once per uncommitted stretch, at most every 6 hours.",
      variants: [
        [ "plain", "You've coded about {uncommitted_text} on {project} since your last commit. A quick commit keeps it safe and counts toward your ship.{prize_note}" ],
        [ "short", "Time to commit your work. {uncommitted_text} of coding on {project} isn't committed yet." ]
      ] },
    { key: "ship_reminder_dm", name: "Ship reminder (from the dashboard's decision)", cooldown: 24, buttons: SHIP_BUTTON, counts_toward_caps: false,
      description: "After a sync, when the dashboard would say you can ship. Once per ship window, at most every 24 hours. Never held back by the global DM caps. While enabled, the old hours-based ship reminder sends nothing.",
      variants: [
        [ "plain", "You have enough coding time to ship {project}: {window_text} since your last ship.{commit_note}{prize_note}" ],
        [ "coins", "{project} is ready to ship. {window_text} of coding is waiting to turn into coins.{commit_note}{prize_note}" ]
      ] }
  ].freeze

  def up
    MESSAGES.each do |message|
      execute <<~SQL.squish
        INSERT INTO dm_messages (key, name, description, trigger, audience, preference_kind, enabled, cooldown_hours, counts_toward_caps, holdout_percent, created_at, updated_at)
        VALUES (#{connection.quote(message[:key])}, #{connection.quote(message[:name])}, #{connection.quote(message[:description])}, 'after_sync', 'everyone', 'ship_reminder', FALSE, #{message[:cooldown]}, #{message[:counts_toward_caps] ? 'TRUE' : 'FALSE'}, 0, NOW(), NOW())
        ON CONFLICT (key) DO NOTHING
      SQL
      message[:variants].each do |label, body|
        execute <<~SQL.squish
          INSERT INTO dm_variants (dm_message_id, label, body, buttons, weight, active, created_at, updated_at)
          SELECT id, #{connection.quote(label)}, #{connection.quote(body)}, #{connection.quote(message[:buttons].to_json)}::jsonb, 1, TRUE, NOW(), NOW()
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
