module Quests
  # Tunables from config/game.yml under `quests:`. Read through `Quests::Config.current`; `reset!` and `from_hash` let tests build a
  # variant. Numbers are checked once, here, and kept as integers (the percent is also kept as basis points so no float enters a payout).
  Config = Data.define(:difficulties, :max_per_ship, :bonus_hours_cap, :attach_window_days, :title_max_chars, :description_max_chars) do
    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:quests))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      new(difficulties: difficulties(raw.fetch(:difficulties)),
          max_per_ship: integer(raw.fetch(:max_per_ship), "quests.max_per_ship", 1, 10),
          bonus_hours_cap: integer(raw.fetch(:bonus_hours_cap), "quests.bonus_hours_cap", 1, 100),
          attach_window_days: integer(raw.fetch(:attach_window_days), "quests.attach_window_days", 0, 60),
          title_max_chars: integer(raw.fetch(:title_max_chars), "quests.title_max_chars", 1, 80),
          description_max_chars: integer(raw.fetch(:description_max_chars), "quests.description_max_chars", 1, 2000))
    end

    # { "easy" => 5, ... } in tier order (easiest first), each a whole percent.
    def self.difficulties(raw)
      raise ArgumentError, "game.yml: quests.difficulties must name at least one difficulty" unless raw.respond_to?(:to_h) && raw.to_h.any?

      raw.to_h.to_h { |name, percent| [ name.to_s, integer(percent, "quests.difficulties.#{name}", 1, 100) ] }.freeze
    end
    private_class_method :difficulties

    def self.integer(value, name, minimum, maximum)
      raise ArgumentError, "game.yml: #{name} must be an integer from #{minimum} to #{maximum}" unless value.is_a?(Integer) && value.between?(minimum, maximum)

      value
    end
    private_class_method :integer

    # The difficulty names, easiest first. A day needs one quest of each (so this is also how many quests a day should have).
    def tiers = difficulties.keys

    def per_day = tiers.size

    def default_difficulty = tiers.fetch(tiers.size / 2)

    # One quest's bonus for a difficulty, in percent and in basis points of the base coins it covers (10% is 1000).
    def percent(difficulty) = difficulties.fetch(difficulty.to_s)

    def bonus_bps(difficulty) = percent(difficulty) * 100

    def bonus_seconds_cap = bonus_hours_cap * 3600

    # The most a ship can gain, in percent: one quest of each tier (a ship never carries two of one), the `max_per_ship` biggest.
    def max_percent = difficulties.values.sort.reverse.first(max_per_ship).sum

    # "Hard · +15%": what a quest shows a player and a reviewer.
    def label(difficulty) = "#{difficulty.to_s.capitalize} · +#{percent(difficulty)}%"
  end
end
