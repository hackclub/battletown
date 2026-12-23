class AdminMetrics
  # Tunables from config/game.yml under `admin:`. Read through `AdminMetrics::Config.current` (checked once at boot,
  # config/initializers/admin_metrics.rb, so a bad value stops the app from starting rather than the first admin page).
  #   dau_min_coded_seconds         the HEADLINE daily active people: Hackatime seconds a day on a linked live project
  #   dau_either_min_coded_seconds  the coding side of the secondary "active either way" figure (platform use OR this much linked coding)
  #   dau_time_zone                 the IANA zone the staff numbers' days run in (AdminClock): America/New_York
  Config = Data.define(:dau_min_coded_seconds, :dau_either_min_coded_seconds, :dau_time_zone) do
    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:admin))
    end

    def self.reset! = @current = nil

    def self.from_hash(hash)
      new(dau_min_coded_seconds: seconds!(hash, :dau_min_coded_seconds), dau_either_min_coded_seconds: seconds!(hash, :dau_either_min_coded_seconds),
          dau_time_zone: zone!(hash.fetch(:dau_time_zone)))
    end

    def self.seconds!(hash, key)
      seconds = hash.fetch(key)
      raise ArgumentError, "game.yml: admin.#{key} must be a positive integer (seconds)" unless seconds.is_a?(Integer) && seconds.positive?
      raise ArgumentError, "game.yml: admin.#{key} can be at most #{HourEntry::MAX_SECONDS} (one day)" if seconds > HourEntry::MAX_SECONDS

      seconds
    end

    # Only a canonical IANA name (not a Rails name like "Eastern Time (US & Canada)", not an offset): it goes into SQL as AT TIME ZONE '<name>',
    # and PostgreSQL knows the IANA names, not the Rails ones.
    def self.zone!(name)
      unless name.is_a?(String) && TZInfo::Timezone.all_identifiers.include?(name)
        raise ArgumentError, "game.yml: admin.dau_time_zone #{name.inspect} must be an IANA time zone name like America/New_York"
      end

      name
    end
    private_class_method :seconds!, :zone!

    # The zone as ActiveSupport::TimeZone.
    def time_zone = ActiveSupport::TimeZone[dau_time_zone]
  end
end
