module Quests
  # Tunables from config/game.yml under `quests:`. Read through `Quests::Config.current`; `reset!` and `from_hash` let tests build a
  # variant. Numbers are checked once, here, and kept as integers (the percent is also kept as basis points so no float enters a payout).
  Config = Data.define(:bonus_percent, :max_per_ship, :bonus_hours_cap, :attach_window_days, :per_day, :title_max_chars, :description_max_chars) do
    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:quests))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      new(bonus_percent: integer(raw.fetch(:bonus_percent), "quests.bonus_percent", 1, 100),
          max_per_ship: integer(raw.fetch(:max_per_ship), "quests.max_per_ship", 1, 10),
          bonus_hours_cap: integer(raw.fetch(:bonus_hours_cap), "quests.bonus_hours_cap", 1, 100),
          attach_window_days: integer(raw.fetch(:attach_window_days), "quests.attach_window_days", 0, 60),
          per_day: integer(raw.fetch(:per_day), "quests.per_day", 1, 20),
          title_max_chars: integer(raw.fetch(:title_max_chars), "quests.title_max_chars", 1, 80),
          description_max_chars: integer(raw.fetch(:description_max_chars), "quests.description_max_chars", 1, 2000))
    end

    def self.integer(value, name, minimum, maximum)
      raise ArgumentError, "game.yml: #{name} must be an integer from #{minimum} to #{maximum}" unless value.is_a?(Integer) && value.between?(minimum, maximum)

      value
    end
    private_class_method :integer

    # One quest's bonus in basis points of the base coins it covers (30% is 3000).
    def bonus_bps = bonus_percent * 100

    def bonus_seconds_cap = bonus_hours_cap * 3600

    # The most a ship can gain, in percent (3 quests of 30% is 90).
    def max_percent = bonus_percent * max_per_ship
  end
end
