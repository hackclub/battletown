module Nps
  # Retention, both for things a teen typed or that say when they were around. Safe to repeat. Runs whether or not the `nps` flag is on,
  # because deleting data must never depend on a feature switch.
  #
  # - The free-text answers (`doing_well`, `improve` and the legacy `comment`) can hold personal data, so they are emptied (set to NULL)
  #   once older than `nps.comment_retention_days`. The scores stay: they are numbers about no one.
  # - `nps_states.last_seen_at` is only ever compared with `nps.presence_hours`, so it is set to NULL after `nps.presence_retention_days`.
  # Neither reaches an Airtable copy of an answer (that push is create-only; removing a row there is a job for the base's admins).
  module Prune
    Result = Data.define(:emptied, :last_seen_cleared)

    module_function

    def call(now: Time.current, config: Config.current)
      Result.new(emptied: empty_text(now, config), last_seen_cleared: clear_last_seen(now, config))
    end

    # How many answers lost their free text.
    def empty_text(now, config)
      NpsResponse.where(answered_at: ...(now - config.comment_retention_days.days))
                 .where("comment IS NOT NULL OR doing_well IS NOT NULL OR improve IS NOT NULL")
                 .update_all(comment: nil, doing_well: nil, improve: nil, updated_at: now)
    end

    # How many people's last-seen time was cleared.
    def clear_last_seen(now, config)
      NpsState.where(last_seen_at: ...(now - config.presence_retention)).update_all(last_seen_at: nil, updated_at: now)
    end
  end
end
