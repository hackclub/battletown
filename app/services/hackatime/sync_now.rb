module Hackatime
  # Keeps a player's hours fresh without waiting for the hourly `hackatime:sync` cron: a dashboard visit asks for a background sync of that one
  # player's last two days, at most once per MIN_INTERVAL each (so Hackatime sees at most ~1 small request pair per player per minute, and only for
  # players who are looking). The cron stays as the safety net for everyone else.
  #
  #   Hackatime::SyncNow.later(user)   # cheap, never raises, does nothing unless live hours are on and the player is connected
  #
  # A dashboard request passes `requested_at:` (and `via:`, what kind of request it was) so the job can log how fresh the page was.
  module SyncNow
    MIN_INTERVAL = 60.seconds
    DAYS = 2

    module_function

    def later(user, requested_at: nil, via: "page")
      return unless due?(user)
      return unless Rails.cache.write("hackatime_sync_now:#{user.id}", true, expires_in: MIN_INTERVAL, unless_exist: true)

      args = requested_at ? [ user.id, requested_at.to_f, via ] : [ user.id ]
      ActiveRecord.after_all_transactions_commit { HackatimeSyncJob.perform_later(*args) }
      nil
    rescue StandardError => error
      Rails.logger.warn("Hackatime::SyncNow: could not queue a sync (#{error.class})")
      nil
    end

    # The same sync, run now instead of queued: for the ship form, where a player who just coded needs the new time on the page they are looking at
    # (not on the next visit). Same throttle and same job (HackatimeSyncJob never raises), so a page waits at most one small Hackatime request pair.
    def now(user)
      return unless due?(user)
      return unless Rails.cache.write("hackatime_sync_now:#{user.id}", true, expires_in: MIN_INTERVAL, unless_exist: true)

      HackatimeSyncJob.perform_now(user.id)
      nil
    rescue StandardError => error
      Rails.logger.warn("Hackatime::SyncNow: could not sync now (#{error.class})")
      nil
    end

    def due?(user)
      return false unless user && Hackatime.source_name == "http"

      connection = user.hackatime_connection
      connection.present? && !connection.needs_reconnect? && (connection.last_synced_at.nil? || connection.last_synced_at < MIN_INTERVAL.ago)
    end
  end
end
