# The DMs ported from Save Point (the ones its data said worked), every one switched OFF: cheer (Dms::Cheer, with a 50% no-DM holdout for the first A/B test),
# streak_saver (Dms::StreakSaver), the two milestones (Dms::Milestones) and plugin_setup (Dms::PluginSetup). Plain SQL, so the migration keeps working whatever
# the models become. Safe to run twice. The copy is a draft in Battletown's voice; Armand edits it in admin.
class SeedPortedDms < ActiveRecord::Migration[8.1]
  def self.link(label, url = "{dashboard_url}") = [ { "label" => label, "kind" => "link", "url_template" => url, "style" => "primary" } ].freeze

  # Save Point GIF pools (config/dm_gifs.yml: celebration, nudge.cheer_streak, nudge.plugin), copied here so the migration needs no app code. Shown only while DM_GIFS=1.
  CELEBRATION_GIFS = [
    { "url" => "https://media.giphy.com/media/rXQ5Aex4FZiej6sKTZ/giphy.gif", "alt" => "Cartoon white blob character with big black eyes as confetti falls over it" },
    { "url" => "https://media.giphy.com/media/XP7vXcpGLLeRMjQHax/giphy.gif", "alt" => "Black and white cat in a propeller cap holding a lollipop while confetti falls" },
    { "url" => "https://media.giphy.com/media/avc09zuOkpWQ5QG4XL/giphy.gif", "alt" => "Tiny pixel art yellow emoji with raised arms cheering" },
    { "url" => "https://media.giphy.com/media/lMnz7yJueBEBpmLcKh/giphy.gif", "alt" => "A hand grabbing a pixel art yellow emoji with wide eyes and an open mouth" },
    { "url" => "https://media.giphy.com/media/Dkya9KdPOSKAVsLfX8/giphy.gif", "alt" => "Roblox character with a smiling face cheering with both arms raised" },
    { "url" => "https://media.giphy.com/media/KnK7ZMiTmgcxnod3nA/giphy.gif", "alt" => "Grey kitten jumping up at a glass door" },
    { "url" => "https://media.giphy.com/media/TP1pUJu9nusz7b1oXq/giphy.gif", "alt" => "Yellow emoji with a party hat celebrating over a cake as confetti falls" },
    { "url" => "https://media.giphy.com/media/196tRfkjSurbH0dHsF/giphy.gif", "alt" => "Yellow emoji with big eyes spinning and shouting with its mouth open" },
    { "url" => "https://media.giphy.com/media/dF55QwRkLWYIANQnMf/giphy.gif", "alt" => "A cortisol level gauge with its needle sitting in the low green zone" }
  ].freeze

  CHEER_STREAK_GIFS = [
    { "url" => "https://media.giphy.com/media/7lsw8RenVcjCM/giphy.gif", "alt" => "Pixel art Nyan Cat flying with a rainbow trail" },
    { "url" => "https://media.giphy.com/media/TP1pUJu9nusz7b1oXq/giphy.gif", "alt" => "Yellow emoji with a party hat celebrating over a cake as confetti falls" },
    { "url" => "https://media.giphy.com/media/avc09zuOkpWQ5QG4XL/giphy.gif", "alt" => "Tiny pixel art yellow emoji with raised arms cheering" },
    { "url" => "https://media.giphy.com/media/dF55QwRkLWYIANQnMf/giphy.gif", "alt" => "A cortisol level gauge with its needle sitting in the low green zone" }
  ].freeze

  PLUGIN_GIFS = [
    { "url" => "https://media.giphy.com/media/lP8ezu4iNVmZYOZn3j/giphy.gif", "alt" => "Pixel art cat sitting at a desk typing on a computer" }
  ].freeze

  MESSAGES = [
    { key: "cheer", name: "Cheer", trigger: "after_sync", cooldown: 0, max: nil, caps: false, holdout: 50,
      description: "After a sync, the first time the player's day counts (a 15-minute streak day). One per local day, never part of the global caps. 50% of players are held out and get no cheer: the first A/B test, cheer against no cheer.",
      variants: [
        [ "progress", "{minutes} minutes logged, and your day counts! {progress_line}", link("See your progress"), CELEBRATION_GIFS ],
        [ "streak", "{minutes} minutes logged, and your day counts! {streak_line} Day {next_day} is worth a {next_bonus} bonus on your coins.", link("See your streak"), CHEER_STREAK_GIFS ]
      ] },
    { key: "streak_saver", name: "Streak saver", trigger: "scheduled", cooldown: 0, max: nil, caps: true, holdout: 0,
      description: "In the evening (the player's own 18:00 to 21:00, never in quiet hours), to a player with a streak of 2+ days whose day has not counted yet. At most once per streak. Scheduled: dms:streak_saver every 15 minutes.",
      variants: [
        [ "default", "Your {streak_days}-day streak is waiting on you. A {mark_minutes}-minute session before midnight makes it day {next_day}, worth a {next_bonus} bonus on your coins.{freeze_note}", link("Open your dashboard"), CELEBRATION_GIFS ]
      ] },
    { key: "milestone_first_session", name: "Milestone: first day logged", trigger: "after_sync", cooldown: 0, max: 1, caps: true, holdout: 0,
      description: "Once per player, on their first counted day ever (a veteran never gets it). On that day it speaks instead of the cheer.",
      variants: [
        [ "default", "Your first day is logged! Those {minutes} minutes start your streak. Ship what you build and, once it's approved, those hours turn into coins{prize_tail}.", link("See your dashboard"), CELEBRATION_GIFS ]
      ] },
    { key: "milestone_halfway", name: "Milestone: halfway to the prize", trigger: "after_sync", cooldown: 0, max: 1, caps: true, holdout: 0,
      description: "Once per player, on the first sync after their coin balance reaches half the price of the prize they picked (and not the whole price). Coins arrive when a ship is approved.",
      variants: [
        [ "default", "Halfway there! You have {coins} of {price} toward your *{prize}*.", link("See your progress"), CELEBRATION_GIFS ]
      ] },
    { key: "plugin_setup", name: "Plugin setup", trigger: "after_sync", cooldown: 72, max: 2, caps: true, holdout: 0,
      description: "For a player who connected Hackatime over a day ago and has had no time from it at all: turn the Hackatime plugin on in the editor. At most 2 sends, 72 hours apart.",
      variants: [
        [ "default", "Nothing from your editor has reached Hackatime yet. Turn on the Hackatime plugin in your editor and write a line of code, and your time starts counting in Battletown.", link("Set up the plugin", "{setup_url}"), PLUGIN_GIFS ]
      ] }
  ].freeze

  def up
    MESSAGES.each do |message|
      max = message[:max] ? message[:max] : "NULL"
      execute <<~SQL.squish
        INSERT INTO dm_messages (key, name, description, trigger, audience, enabled, cooldown_hours, max_sends_per_user, counts_toward_caps, holdout_percent, created_at, updated_at)
        VALUES (#{connection.quote(message[:key])}, #{connection.quote(message[:name])}, #{connection.quote(message[:description])}, #{connection.quote(message[:trigger])}, 'players',
                FALSE, #{message[:cooldown]}, #{max}, #{message[:caps] ? 'TRUE' : 'FALSE'}, #{message[:holdout]}, NOW(), NOW())
        ON CONFLICT (key) DO NOTHING
      SQL
      message[:variants].each do |label, body, buttons, gifs|
        execute <<~SQL.squish
          INSERT INTO dm_variants (dm_message_id, label, body, buttons, gifs, weight, active, created_at, updated_at)
          SELECT id, #{connection.quote(label)}, #{connection.quote(body)}, #{connection.quote(buttons.to_json)}::jsonb, #{connection.quote(gifs.to_json)}::jsonb, 1, TRUE, NOW(), NOW()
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
