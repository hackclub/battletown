module Dms
  # The plugin setup DM, ported from Save Point ("turn the Hackatime plugin on"). An after-sync step for a player who connected Hackatime a day or more ago
  # but has had no time from it at all: no hour entry from Hackatime in the ledger, any project, linked or not (time on an unlinked project proves the
  # plugin works, and the project-link nudge covers that case).
  #
  # Eligible: onboarded, a Hackatime connection at least 24 hours old that has synced and does not need reconnecting (a broken link is a different problem),
  # and no Hackatime hour entry ever. The offer goes through Dms::Engine.offer: at most 2 sends (max_sends_per_user), 72 hours apart (cooldown_hours), and
  # one per local date. The button opens Hackatime's editor guides, the page onboarding links to. Its goal (a first hour entry within 48 hours) is marked by
  # Dms::Conversions.
  module PluginSetup
    KEY = "plugin_setup".freeze
    MIN_AGE = 24.hours

    module_function

    # The DmSend (or nil, as Engine.offer does).
    def call(user, now: Time.current)
      return nil unless user&.onboarded?

      today = Hours::Days.today(user.time_zone, now: now)
      subject = "#{KEY}:#{today.iso8601}"
      _message, reason = Engine.check(user: user, key: KEY, subject_key: subject, now: now)
      return nil if reason
      return nil unless connected_without_time?(user, now)

      Engine.offer(user: user, key: KEY, subject_key: subject, vars: { date: today.iso8601 },
                   buttons_vars: { setup_url: OnboardingsHelper::HACKATIME_EDITOR_GUIDES_URL }, now: now)
    end

    def connected_without_time?(user, now)
      connection = user.hackatime_connection
      return false unless connection && !connection.reconnect_needed?(now: now) && connection.last_synced_at
      return false unless connection.connected_at <= now - MIN_AGE

      !HourEntry.where(user_id: user.id, source: "hackatime").exists?
    end
  end
end
