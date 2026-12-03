module Nps
  # When a survey prompt is due. One pure function: it reads the NpsState row it is given (nil for "never closed"), the user's
  # `onboarded_at` and time zone, and the config. No database, no flags, no clock but `now`.
  #
  # All waits are absolute seconds (a daylight saving change inside three days never moves them); only the prompt window, which
  # names one due prompt, is a local date.
  #
  #   closed_at = the later of the last answer and the last dismissal of Orpheus
  #   interval  = nps.interval_days, or nps.backoff_interval_days after nps.dismiss_backoff_after dismissals in a row
  #   due_since = closed_at + interval            (first ask: onboarded_at + nps.first_ask_after_hours)
  #   due       = now >= due_since
  #   window    = the person's local date of due_since: the key of this prompt (the unique response row)
  #
  # Answering restarts the clock and resets the dismissal count (Nps::Submit); dismissing restarts it too (Nps::Dismiss). Closing the
  # dialog, Escape and leaving a page are not dismissals and store nothing. The prompt is in-app only: someone who never opens
  # Battletown is never asked.
  module Cadence
    Verdict = Data.define(:due, :reason, :window_date, :due_since, :interval) do
      def due? = due
    end

    module_function

    def verdict(user, state:, now: Time.current, config: Config.current)
      interval = interval_seconds(state, config)
      return Verdict.new(due: false, reason: :not_eligible, window_date: nil, due_since: nil, interval: interval / 86_400) unless Eligibility.participant?(user)

      due_since = due_since(user, state, interval, config)
      due = now >= due_since
      Verdict.new(due: due, reason: reason(state, due), window_date: Hours::Days.local_date(due_since, user), due_since: due_since, interval: interval / 86_400)
    end

    # People who sent Orpheus away this many times in a row, for the `nth` bucket of the analytics events (the first ask is nth 1).
    def ignored_in_a_row(state) = state ? state.dismissals_in_a_row : 0

    def interval_seconds(state, config)
      state && state.dismissals_in_a_row >= config.dismiss_backoff_after ? config.backoff_interval : config.interval
    end
    private_class_method :interval_seconds

    def due_since(user, state, interval, config)
      closed = state&.closed_at
      closed ? closed + interval : user.onboarded_at + config.first_ask_after
    end
    private_class_method :due_since

    def reason(state, due)
      return :ok if due

      state.nil? || state.closed_at.nil? ? :too_new : :not_due
    end
    private_class_method :reason
  end
end
