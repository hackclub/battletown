module Dms
  # What runs for a player right after their Hackatime hours were synced (HackatimeSyncJob, and the hackatime:sync rake task per user). A plain ordered
  # list: later engine DMs that trigger on a sync add a step here. Each step is `call(user, now:)`. A step that raises is reported (Rails.error) and the
  # next one still runs, so one broken DM never stops the others or the sync. Not part of Hours::Sync, which only credits hours.
  module AfterSync
    STEPS = [ Dms::LinkNudge ].freeze

    module_function

    def call(user, now: Time.current, steps: STEPS)
      steps.each do |step|
        step.call(user, now: now)
      rescue StandardError => error
        Rails.error.report(error, handled: true, severity: :error, context: { step: step.respond_to?(:name) ? step.name : step.class.name })
      end
      nil
    end
  end
end
