module Nps
  # Tunables from config/game.yml under `nps:`. Read through `Nps::Config.current` (memoised; `current.with(...)` builds a
  # variant for a test). Every value is a positive whole number.
  #
  # The first five are the clock of the original timing (24 hours after onboarding, then every 3 days). The rest are the staged timing (flag
  # `nps_stages`, docs/nps-timing-plan-2026-12-15.md): the thresholds that open an ask, the gap between asks and the length of the closing stage.
  Config = Data.define(:interval_days, :first_ask_after_hours, :dismiss_backoff_after, :backoff_interval_days, :comment_retention_days,
                       :played_seconds, :played_dates, :stuck_seconds, :gap_days, :closing_days) do
    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:nps))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      new(
        interval_days: positive(raw, :interval_days),
        first_ask_after_hours: positive(raw, :first_ask_after_hours),
        dismiss_backoff_after: positive(raw, :dismiss_backoff_after),
        backoff_interval_days: positive(raw, :backoff_interval_days),
        comment_retention_days: positive(raw, :comment_retention_days),
        played_seconds: positive(raw, :played_seconds),
        played_dates: positive(raw, :played_dates),
        stuck_seconds: positive(raw, :stuck_seconds),
        gap_days: positive(raw, :gap_days),
        closing_days: positive(raw, :closing_days)
      )
    end

    def self.positive(raw, key)
      value = raw.fetch(key)
      raise ArgumentError, "game.yml: nps.#{key} must be a positive whole number" unless value.is_a?(Integer) && value.positive?

      value
    end
    private_class_method :positive

    # Whole seconds, not `.days`: a wait is a number of absolute instants, so a daylight saving change inside it never moves it.
    def interval = interval_days * 86_400
    def backoff_interval = backoff_interval_days * 86_400
    def first_ask_after = first_ask_after_hours * 3600
    def gap = gap_days * 86_400
  end
end
