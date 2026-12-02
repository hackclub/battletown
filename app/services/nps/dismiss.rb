module Nps
  # Orpheus sent away ("Not now", Delete, or shooed off the bottom edge): the one write that closes a due prompt without an answer.
  #
  #   Nps::Dismiss.call(user:, via: "not_now")   # -> Result(status: :dismissed | :noop)
  #
  # Only changes anything while a prompt is due, under the person's row lock, so a second tab, a retry or a double click is a no-op and
  # never counts twice (and an answer made in another tab wins). It restarts the 3-day clock, adds to `dismissals_in_a_row` (three in a
  # row stretch the wait to 7 days; an answer resets it) and resets the unanswered-DM count: someone who engages again is asked by Slack
  # again. Closing the dialog, Escape and leaving the page are NOT dismissals and never reach this.
  module Dismiss
    VIA = %w[shoo not_now].freeze
    Result = Data.define(:status) do
      def dismissed? = status == :dismissed
    end

    module_function

    def call(user:, via: "not_now", now: Time.current, config: Config.current)
      via = "not_now" unless VIA.include?(via)
      NpsState.transaction do
        state = NpsState.for_user(user).lock!
        next Result.new(status: :noop) unless Cadence.verdict(user, state: state, now: now, config: config).due?

        state.update!(last_dismissed_at: now, dismissals_in_a_row: state.dismissals_in_a_row + 1, dms_unanswered_in_a_row: 0)
        Analytics::Product.nps_prompt_dismissed(user, via: via, streak: state.dismissals_in_a_row)
        Result.new(status: :dismissed)
      end
    end
  end
end
