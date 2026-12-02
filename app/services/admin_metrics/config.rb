class AdminMetrics
  # Tunables from config/game.yml under `admin:`. Read through `AdminMetrics::Config.current`.
  Config = Data.define(:dau_min_coded_seconds) do
    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:admin))
    end

    def self.reset! = @current = nil

    def self.from_hash(hash)
      seconds = hash.fetch(:dau_min_coded_seconds)
      raise ArgumentError, "game.yml: admin.dau_min_coded_seconds must be a positive integer (seconds)" unless seconds.is_a?(Integer) && seconds.positive?
      raise ArgumentError, "game.yml: admin.dau_min_coded_seconds can be at most #{HourEntry::MAX_SECONDS} (one day)" if seconds > HourEntry::MAX_SECONDS

      new(dau_min_coded_seconds: seconds)
    end
  end
end
