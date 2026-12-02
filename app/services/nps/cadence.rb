module Nps
  # When a survey prompt is due. One pure function: it reads the NpsState row it is given (nil for "never closed, never seen"),
  # the user's `onboarded_at` and time zone, and the config. No database, no flags, no clock but `now`.
  #
  # All waits are absolute seconds (a daylight saving change inside three days never moves them); only the prompt window, which
  # names one due prompt, is a local date.
  #
  #   closed_at = the later of the last answer and the last dismissal of Orpheus
  #   interval  = nps.interval_days, or nps.backoff_interval_days after nps.dismiss_backoff_after dismissals in a row
  #   due_since = closed_at + interval            (first ask: onboarded_at + nps.first_ask_after_hours)
  #               a Slack DM sent after closed_at that is itself a whole interval old and still unanswered was ignored, and
  #               restarts the clock: due_since = last_dm_sent_at + interval (a "lapse", so the next DM goes 3 days after it)
  #   due       = now >= due_since
  #   window    = the person's local date of due_since: the key of this prompt for both channels (the unique response row, the DM key)
  #
  # Answering restarts the clock and resets both "in a row" counters (Nps::Submit); dismissing restarts it too (Nps::Dismiss).
  # Closing the dialog, Escape and leaving a page are not dismissals and store nothing.
  module Cadence
    Verdict = Data.define(:due, :reason, :window_date, :due_since, :on_platform, :interval) do
      def due? = due
    end

    module_function

    def verdict(user, state:, now: Time.current, config: Config.current)
      on_platform = Presence.on_platform?(state, now: now, config: config)
      interval = interval_seconds(state, config)
      return Verdict.new(due: false, reason: :not_eligible, window_date: nil, due_since: nil, on_platform: on_platform, interval: interval / 86_400) unless Eligibility.participant?(user)

      due_since = due_since(user, state, interval, now, config)
      due = now >= due_since
      Verdict.new(due: due, reason: reason(state, due, due_since, now), window_date: Hours::Days.local_date(due_since, user), due_since: due_since,
                  on_platform: on_platform, interval: interval / 86_400)
    end

    # People who ignored (dismissed or never answered a DM) this many prompts in a row, for the `nth` bucket of the analytics events.
    def ignored_in_a_row(state) = state ? state.dismissals_in_a_row + state.dms_unanswered_in_a_row : 0

    def interval_seconds(state, config)
      state && state.dismissals_in_a_row >= config.dismiss_backoff_after ? config.backoff_interval : config.interval
    end
    private_class_method :interval_seconds

    def due_since(user, state, interval, now, config)
      closed = state&.closed_at
      dm = state&.last_dm_sent_at
      return dm + interval if dm && (closed.nil? || dm > closed) && dm + interval <= now

      closed ? closed + interval : user.onboarded_at + config.first_ask_after
    end
    private_class_method :due_since

    def reason(state, due, due_since, now)
      return :ok if due

      never_asked = state.nil? || (state.closed_at.nil? && state.last_dm_sent_at.nil?)
      never_asked && now < due_since ? :too_new : :not_due
    end
    private_class_method :reason
  end
end
