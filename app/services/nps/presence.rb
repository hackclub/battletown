module Nps
  # "On the platform": the person made a signed-in page request in the last `nps.presence_hours`. The one signal is
  # `nps_states.last_seen_at`, written at most once per `nps.presence_write_minutes` per person (NpsCadence, after the response is
  # built) with one upsert on the unique user index. It decides the channel for a due survey: people on the platform get the in-app
  # prompt (Orpheus), people who are not get the Slack DM.
  #
  # Operational data only: never shown per person, never exported, set to NULL by Nps::Prune after `nps.presence_retention_days`
  # (it is only ever compared with `presence_hours`), deleted with the user.
  module Presence
    module_function

    def on_platform?(state, now: Time.current, config: Config.current)
      seen = state&.last_seen_at
      seen.present? && seen > now - config.presence_window
    end

    # True when the stored time is old enough (or missing) that a page view should write a new one. A memory compare against the
    # row the request already loaded: the common page view writes nothing.
    def stale?(state, now: Time.current, config: Config.current)
      state&.last_seen_at.nil? || state.last_seen_at <= now - config.presence_write_every
    end

    # One INSERT ... ON CONFLICT: creates the person's row on the first page view, otherwise only moves `last_seen_at` (and
    # `updated_at`) forward. Never raises for a database problem: a missed stamp only means a later one catches up.
    def stamp!(user, now: Time.current)
      NpsState.upsert({ user_id: user.id, last_seen_at: now }, unique_by: :index_nps_states_on_user_id, update_only: [ :last_seen_at ])
      true
    rescue ActiveRecord::ActiveRecordError => error
      Rails.logger.warn("nps.presence not_stamped error=#{error.class.name}")
      false
    end
  end
end
