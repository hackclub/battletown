module Dms
  # The plugin setup DM, ported from Save Point ("turn the Hackatime plugin on"). A comfort-lane candidate for the decider (Dms::Pacing), at a daytime idle run, for a player who connected Hackatime a day or more ago
  # but has had no time from it at all: no hour entry from Hackatime in the ledger, any project, linked or not (time on an unlinked project proves the
  # plugin works, and the project-link nudge covers that case).
  #
  # Dms::GettingStarted took over this audience: this message steps aside (candidate is nil) for anyone it is on for or was sent to, and stays in place, off.
  #
  # Eligible: onboarded, a Hackatime connection at least 24 hours old that has synced and does not need reconnecting (a broken link is a different problem),
  # and no Hackatime hour entry ever. It goes through Dms::Engine.offer: at most 2 sends (max_sends_per_user), 72 hours apart (cooldown_hours), and
  # one per local date. The button opens Hackatime's editor guides, the page onboarding links to. Its goal (a first hour entry within 48 hours) is marked by
  # Dms::Conversions.
  module PluginSetup
    KEY = "plugin_setup".freeze
    MIN_AGE = 24.hours

    module_function

    # A Dms::Pacing::Candidate (or nil). `state` is a Dms::Pacing::State. The second send (3 days after the first) is the one bump.
    def candidate(state)
      user = state.user
      return nil unless user&.onboarded?

      subject = "#{KEY}:#{state.today.iso8601}"
      return nil if GettingStarted.takes_over?(user) # the getting-started message took over this audience (and never goes to the same person)
      return nil if Engine.check(user: user, key: KEY, subject_key: subject, now: state.now).last
      return nil unless connected_without_time?(user, state.now)

      earlier = DmSend.counted.where(user_id: user.id, dm_message_id: DmMessage.where(key: KEY).select(:id)).exists?
      Pacing::Candidate.build(key: KEY, lane: "comfort", need: :plugin, subject_key: subject, vars: { date: state.today.iso8601 }, idle_only: true, bump: earlier,
                              buttons_vars: { setup_url: OnboardingsHelper::HACKATIME_EDITOR_GUIDES_URL })
    end

    def connected_without_time?(user, now)
      connection = user.hackatime_connection
      return false unless connection && !connection.reconnect_needed?(now: now) && connection.last_synced_at
      return false unless connection.connected_at <= now - MIN_AGE

      !hackatime_time?(user)
    end

    # Any Hackatime hour entry at all, on any project, linked or not.
    def hackatime_time?(user) = HourEntry.where(user_id: user.id, source: "hackatime").exists?
  end
end
