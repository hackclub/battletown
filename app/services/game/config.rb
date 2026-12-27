require "bigdecimal"

module Game
  # Typed view of config/game.yml (coins and streaks keys). Everything is converted once, here, into integers so the
  # arithmetic that follows never touches a float: the multiplier becomes thousandths, the ramp becomes basis points
  # (1 bp = 0.01%). `Config.current` is memoised; build a variant with `current.with(...)` (tests do).
  #
  # Coins are always whole (Coins::Conversion), so every value here is checked when it is built, however it is built
  # (from game.yml, `new` or `with`): each number must be an Integer (a Float is refused). The deflation settings must make
  # sense together: the start and the taper are positive, and the multiplier is in (0, 1]. The deflated rate (coins_per_hour x
  # the multiplier) no longer has to be a whole number of coins an hour: the rate falls along a straight line, so a span's coins
  # are an exact fraction that Coins::Conversion rounds ONCE at the end, to a whole coin.
  # The streak bonus on a day is a share of that day's coins, so it can be a fraction until the payout rounds it once.
  # `max_total_bonus_bps` is the cap on all bonuses of one ship together; Game::BonusCap checks the other configs against it.
  #
  # Ship deflation (coins only, never boss damage) is a gradient: full rate until `deflation_start` (counted in hours since the
  # previous ship, or since the project's first ship's own start for a project's FIRST ship, where it starts later), then a straight
  # fall over `deflation_taper` to coins_per_hour x multiplier, then flat.
  Config = Data.define(:coins_per_hour, :deflation_start_seconds, :first_ship_deflation_start_seconds, :deflation_taper_seconds, :ship_warning_seconds,
                       :deflation_multiplier_milli, :deflation_from, :quick_seconds,
                       :goal_seconds, :cooldown_seconds, :grace_seconds, :freeze_regen_days, :freeze_starts_available, :ramp_bps,
                       :max_total_bonus_bps) do
    def initialize(**fields)
      %i[coins_per_hour deflation_start_seconds first_ship_deflation_start_seconds deflation_taper_seconds ship_warning_seconds deflation_multiplier_milli quick_seconds goal_seconds cooldown_seconds grace_seconds freeze_regen_days
         max_total_bonus_bps].each do |name|
        raise ArgumentError, "Game::Config #{name} must be an Integer, got #{fields[name].inspect}" unless fields[name].is_a?(Integer)
      end
      unless Array(fields[:ramp_bps]).all?(Integer)
        raise ArgumentError, "Game::Config ramp_bps must be Integers, got #{fields[:ramp_bps].inspect}"
      end
      unless fields[:deflation_start_seconds].positive? && fields[:first_ship_deflation_start_seconds].positive? && fields[:deflation_taper_seconds].positive? && fields[:ship_warning_seconds].positive?
        raise ArgumentError, "game.yml: coins.deflation_start_hours, first_ship_deflation_start_hours and deflation_taper_hours and ship_warning_hours must all be positive"
      end
      unless fields[:first_ship_deflation_start_seconds] >= fields[:deflation_start_seconds]
        raise ArgumentError, "game.yml: coins.first_ship_deflation_start_hours must be at least coins.deflation_start_hours"
      end
      unless (1..1000).cover?(fields[:deflation_multiplier_milli])
        raise ArgumentError, "game.yml: coins.deflation_multiplier must be above 0 and at most 1"
      end

      unless fields[:deflation_from].nil? || fields[:deflation_from].is_a?(Time)
        raise ArgumentError, "Game::Config deflation_from must be a Time or nil, got #{fields[:deflation_from].inspect}"
      end

      super
    end

    # Hours coded before `deflation_from` are never deflated. The hours ledger records the LOCAL DATE the coding happened on (HourEntry#local_date), not an
    # instant, so a date counts as "after" only when the whole date starts at or after the cutoff in the player's own zone: a date the cutoff falls
    # inside is treated as before it (the player never pays less for time the cutoff might not cover). nil cutoff: every date can deflate.
    def deflates_on?(date, zone) = deflation_from.nil? || zone.local(date.year, date.month, date.day) >= deflation_from

    # The set of those dates (of `dates`) that can deflate, or nil when there is no cutoff (all of them): what Coins::ShipPayout takes as `deflating_dates`.
    def deflating_dates(dates, zone) = deflation_from.nil? ? nil : Array(dates).select { |date| deflates_on?(date, zone) }.to_set

    # Where the rate starts to fall, in seconds since the previous ship (since the project's start for a first ship).
    def deflation_start_for(first_ship) = first_ship ? first_ship_deflation_start_seconds : deflation_start_seconds

    # Where it reaches the floor and stays there.
    def deflation_full_for(first_ship) = deflation_start_for(first_ship) + deflation_taper_seconds

    # The floor rate in coins an hour (exact; 10 x 0.8 = 8). A Rational so nothing is rounded early.
    def deflated_coins_per_hour = Rational(coins_per_hour * deflation_multiplier_milli, 1000)

    def self.current
      @current ||= from_hash(Rails.application.config_for(:game))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(hash)
      coins = hash.fetch(:coins)
      streaks = hash.fetch(:streaks)
      new(
        coins_per_hour: positive_integer(coins.fetch(:per_approved_hour), "coins.per_approved_hour"),
        deflation_start_seconds: positive_integer(coins.fetch(:deflation_start_hours), "coins.deflation_start_hours") * 3600,
        first_ship_deflation_start_seconds: positive_integer(coins.fetch(:first_ship_deflation_start_hours), "coins.first_ship_deflation_start_hours") * 3600,
        deflation_taper_seconds: positive_integer(coins.fetch(:deflation_taper_hours), "coins.deflation_taper_hours") * 3600,
        ship_warning_seconds: positive_integer(coins.fetch(:ship_warning_hours), "coins.ship_warning_hours") * 3600,
        deflation_multiplier_milli: scaled(coins.fetch(:deflation_multiplier), 1000, "coins.deflation_multiplier", 1..1000),
        deflation_from: parse_cutoff(coins[:deflation_from]),
        quick_seconds: positive_integer(streaks.fetch(:quick_minutes), "streaks.quick_minutes") * 60,
        goal_seconds: positive_integer(streaks.fetch(:goal_minutes), "streaks.goal_minutes") * 60,
        cooldown_seconds: non_negative_integer(streaks.fetch(:cooldown_hours), "streaks.cooldown_hours") * 3600,
        grace_seconds: non_negative_integer(streaks.fetch(:grace_hours), "streaks.grace_hours") * 3600,
        freeze_regen_days: positive_integer(streaks.fetch(:freeze_regen_days), "streaks.freeze_regen_days"),
        freeze_starts_available: streaks.fetch(:freeze_starts_available) == true,
        ramp_bps: Array(streaks.fetch(:ramp_percent)).map { |percent| scaled(percent, 100, "streaks.ramp_percent", 0..10_000) }.freeze,
        max_total_bonus_bps: non_negative_integer(coins.fetch(:max_total_bonus_percent), "coins.max_total_bonus_percent") * 100
      ).tap { |config| raise ArgumentError, "game.yml: streaks.ramp_percent needs at least one value" if config.ramp_bps.empty? }
    end

    # The game's own daily goal in whole minutes (what the merch track awards on, and a player's goal until they choose a pace).
    def goal_minutes = goal_seconds / 60

    # "YYYY-MM-DD HH:MM" in UTC (a string, or the Time YAML makes of an unquoted one), or blank for no cutoff.
    def self.parse_cutoff(value)
      return nil if value.blank?
      return value.utc if value.is_a?(Time)

      match = /\A(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})\z/.match(value.to_s.strip)
      raise ArgumentError, "game.yml: coins.deflation_from must be blank or \"YYYY-MM-DD HH:MM\" (UTC), got #{value.inspect}" unless match

      Time.utc(*match.captures.map(&:to_i))
    end

    # "8.1" (or the float 8.1 from YAML) times 100, exactly, via BigDecimal; never a float multiplication.
    def self.scaled(value, factor, name, allowed)
      scaled = (BigDecimal(value.to_s) * factor)
      raise ArgumentError, "game.yml: #{name} #{value.inspect} has more precision than supported" unless scaled == scaled.round
      raise ArgumentError, "game.yml: #{name} #{value.inspect} is out of range" unless allowed.cover?(scaled.to_i)
      scaled.to_i
    end

    def self.positive_integer(value, name)
      raise ArgumentError, "game.yml: #{name} must be a positive integer" unless value.is_a?(Integer) && value.positive?
      value
    end

    def self.non_negative_integer(value, name)
      raise ArgumentError, "game.yml: #{name} must be a non-negative integer" unless value.is_a?(Integer) && !value.negative?
      value
    end
    private_class_method :scaled, :parse_cutoff, :positive_integer, :non_negative_integer
  end
end
