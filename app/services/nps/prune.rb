module Nps
  # Retention for things a teen typed. Safe to repeat. Runs whether or not the `nps` flag is on, because deleting data must never depend
  # on a feature switch.
  #
  # - The free-text answers (`doing_well`, `improve` and the legacy `comment`) can hold personal data, so they are emptied (set to NULL)
  #   once older than `nps.comment_retention_days`. The scores stay: they are numbers about no one.
  # Nothing reaches an Airtable copy of an answer: emptying is not a change the push sends (it updates a row only when the person adds to
  # their entry the same day, and never empties a field), and removing a row there is a job for the base's admins.
  module Prune
    module_function

    # How many answers lost their free text.
    def call(now: Time.current, config: Config.current)
      NpsResponse.where(answered_at: ...(now - config.comment_retention_days.days))
                 .where("comment IS NOT NULL OR doing_well IS NOT NULL OR improve IS NOT NULL")
                 .update_all(comment: nil, doing_well: nil, improve: nil, updated_at: now)
    end
  end
end
