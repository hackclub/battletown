# Armand's wording (2026-12-16) for four of the engine DMs, written before they are switched on: the ship reminder, the ship last call, the streak saver and the
# commit reminder. Each of these now has ONE wording, so the second draft variants of the ship reminder ("coins") and the commit reminder ("short") are made
# inactive (kept, never deleted: a variant can have sends). "Ship: it's costing" keeps its wording. The streak saver's freeze line is in Dms::StreakSaver.
# Plain SQL, so the migration keeps working whatever the models become. Safe to run twice. Nothing is switched on here.
class RewordShipStreakAndCommitDms < ActiveRecord::Migration[8.1]
  BODIES = {
    %w[ship_reminder_dm plain] => "it has been {window_text} since you last shipped {project}!!!! :arcadius-panic: ship now to stay on track!",
    %w[ship_last_call plain] => "you have around {left_text} of coding left on {project} until your rate starts being deflated!!! Ship now to keep the full rate! :cat-lock-in:",
    %w[streak_saver default] => "Your {streak_days}-day streak is waiting on you! coding {mark_minutes} minutes before midnight would make your streak bonus {next_bonus} so you can get more coins!!!{freeze_note}",
    %w[commit_reminder plain] => "You've coded about {uncommitted_text} on {project} since your last commit!! Commit regularly to avoid deflation!!"
  }.freeze

  RETIRED = [ %w[ship_reminder_dm coins], %w[commit_reminder short] ].freeze

  def up
    BODIES.each do |(key, label), body|
      execute <<~SQL.squish
        UPDATE dm_variants SET body = #{connection.quote(body)}, active = TRUE, updated_at = NOW()
        FROM dm_messages
        WHERE dm_messages.id = dm_variants.dm_message_id AND dm_messages.key = #{connection.quote(key)} AND dm_variants.label = #{connection.quote(label)}
      SQL
    end
    RETIRED.each do |key, label|
      execute <<~SQL.squish
        UPDATE dm_variants SET active = FALSE, updated_at = NOW()
        FROM dm_messages
        WHERE dm_messages.id = dm_variants.dm_message_id AND dm_messages.key = #{connection.quote(key)} AND dm_variants.label = #{connection.quote(label)}
      SQL
    end
  end

  # The drafts they replaced are in the seed migrations; the wording is edited in admin from here on, so there is nothing to put back.
  def down; end
end
