class AdminMetrics
  # Tunables from config/game.yml under `admin:`. Read through `AdminMetrics::Config.current`.
  #   dau_min_coded_seconds         the HEADLINE daily active people: Hackatime seconds a day on a linked live project
  #   dau_either_min_coded_seconds  the coding side of the secondary "active either way" figure (platform use OR this much linked coding)
  Config = Data.define(:dau_min_coded_seconds, :dau_either_min_coded_seconds) do
    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:admin))
    end

    def self.reset! = @current = nil

    def self.from_hash(hash)
      new(dau_min_coded_seconds: seconds!(hash, :dau_min_coded_seconds), dau_either_min_coded_seconds: seconds!(hash, :dau_either_min_coded_seconds))
    end

    def self.seconds!(hash, key)
      seconds = hash.fetch(key)
      raise ArgumentError, "game.yml: admin.#{key} must be a positive integer (seconds)" unless seconds.is_a?(Integer) && seconds.positive?
      raise ArgumentError, "game.yml: admin.#{key} can be at most #{HourEntry::MAX_SECONDS} (one day)" if seconds > HourEntry::MAX_SECONDS

      seconds
    end
    private_class_method :seconds!
  end
end
