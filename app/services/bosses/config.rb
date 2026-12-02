require "bigdecimal"

module Bosses
  # Tunables from config/game.yml under `boss:`, checked once at load. Read through `Bosses::Config.current`; tests build a variant with
  # `Bosses::Config.current.with(...)` or `Config.from_hash(...)`.
  #
  # Rates are integers in thousandths (the way a boss and a ship store them: 10 HP an hour is 10_000), and the multiplier's percentages are
  # thousandths of a whole too (10% is 100), so the formula in Bosses::Multiplier is integer arithmetic from end to end.
  class Config < Data.define(:slayer_seconds, :start_hp, :start_hp_per_hour_milli, :multiplier, :preview)
    # How the bonus on a boss's base rate grows (see Bosses::Multiplier): `bonus_per_step_milli` for every full `step_hours` shipped in the
    # previous week, at most `max_bonus_milli` in all. 100% is 1000.
    Multiplier = Data.define(:step_hours, :bonus_per_step_milli, :max_bonus_milli) do
      def step_seconds = step_hours * 3600
    end

    # The health bar's preview segment (Bosses::Preview): how long the shared total is reused, and the fewest projects it may be made of.
    Preview = Data.define(:cache_seconds, :min_projects)

    HP_RANGE = 1..100_000
    RATE_MILLI_RANGE = 100..1_000_000
    # The biggest bonus a boss's base may be given, in percent (Ship::MULTIPLIER_MILLI_RANGE is sized from it).
    MAX_BONUS_PERCENT = 10_000

    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:boss))
    end

    def self.reset! = @current = nil

    def self.from_hash(raw)
      multiplier = raw.fetch(:multiplier)
      preview = raw.fetch(:preview)
      new(
        slayer_seconds: integer(raw.fetch(:slayer_seconds), "slayer_seconds", 1..86_400),
        start_hp: integer(raw.fetch(:start_hp), "start_hp", HP_RANGE),
        start_hp_per_hour_milli: milli(raw.fetch(:start_hp_per_hour), "start_hp_per_hour", RATE_MILLI_RANGE),
        multiplier: Multiplier.new(
          step_hours: integer(multiplier.fetch(:step_hours), "multiplier.step_hours", 1..100_000),
          bonus_per_step_milli: integer(multiplier.fetch(:bonus_percent_per_step), "multiplier.bonus_percent_per_step", 0..MAX_BONUS_PERCENT) * 10,
          max_bonus_milli: integer(multiplier.fetch(:max_bonus_percent), "multiplier.max_bonus_percent", 0..MAX_BONUS_PERCENT) * 10
        ),
        preview: Preview.new(
          cache_seconds: integer(preview.fetch(:cache_seconds), "preview.cache_seconds", 1..3600),
          min_projects: integer(preview.fetch(:min_projects), "preview.min_projects", 1..1000)
        )
      )
    end

    def self.integer(value, name, allowed)
      number = Integer(value.to_s, 10, exception: false)
      raise ArgumentError, "game.yml: boss.#{name} #{value.inspect} must be a whole number in #{allowed}" unless number && allowed.cover?(number)

      number
    end

    # A decimal ("10", "13.5") as thousandths, exactly (BigDecimal, never a float multiplication).
    def self.milli(value, name, allowed)
      scaled = BigDecimal(value.to_s) * 1000
      raise ArgumentError, "game.yml: boss.#{name} #{value.inspect} must have at most three decimals and be in range" unless scaled.finite? && scaled == scaled.round && allowed.cover?(scaled.to_i)

      scaled.to_i
    rescue ArgumentError => error
      raise if error.message.start_with?("game.yml")

      raise ArgumentError, "game.yml: boss.#{name} #{value.inspect} must be a number"
    end
  end
end
