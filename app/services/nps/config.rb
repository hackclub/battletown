module Nps
  # Tunables from config/game.yml under `nps:`. Read through `Nps::Config.current` (memoised; `current.with(...)` builds a
  # variant for a test). Every value is a positive whole number, except `dm_default_local_time` ("HH:MM").
  Config = Data.define(:active_seconds, :active_days, :interval_days, :first_ask_after_hours, :dismiss_backoff_after,
                       :backoff_interval_days, :presence_hours, :presence_write_minutes, :presence_retention_days,
                       :max_dms_without_answer, :dm_default_local_time, :dm_max_wait_hours, :token_ttl_days,
                       :comment_retention_days) do
    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:nps))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      new(
        active_seconds: positive(raw, :active_minutes) * 60,
        active_days: positive(raw, :active_days),
        interval_days: positive(raw, :interval_days),
        first_ask_after_hours: positive(raw, :first_ask_after_hours),
        dismiss_backoff_after: positive(raw, :dismiss_backoff_after),
        backoff_interval_days: positive(raw, :backoff_interval_days),
        presence_hours: positive(raw, :presence_hours),
        presence_write_minutes: positive(raw, :presence_write_minutes),
        presence_retention_days: positive(raw, :presence_retention_days),
        max_dms_without_answer: positive(raw, :max_dms_without_answer),
        dm_default_local_time: clock_time(raw, :dm_default_local_time),
        dm_max_wait_hours: positive(raw, :dm_max_wait_hours),
        token_ttl_days: positive(raw, :token_ttl_days),
        comment_retention_days: positive(raw, :comment_retention_days)
      )
    end

    def self.positive(raw, key)
      value = Integer(raw.fetch(key))
      raise ArgumentError, "game.yml: nps.#{key} must be a positive whole number" unless value.positive?

      value
    end
    private_class_method :positive

    def self.clock_time(raw, key)
      value = raw.fetch(key).to_s
      raise ArgumentError, "game.yml: nps.#{key} must look like \"17:00\"" unless value.match?(/\A([01]\d|2[0-3]):([0-5]\d)\z/)

      value
    end
    private_class_method :clock_time

    def token_ttl = token_ttl_days.days

    # Whole seconds, not `.days`: a wait is a number of absolute instants, so a daylight saving change inside it never moves it.
    def interval = interval_days * 86_400
    def backoff_interval = backoff_interval_days * 86_400
    def first_ask_after = first_ask_after_hours * 3600
    def presence_window = presence_hours * 3600
    def presence_write_every = presence_write_minutes * 60
    def presence_retention = presence_retention_days * 86_400
    def dm_max_wait = dm_max_wait_hours * 3600
  end
end
