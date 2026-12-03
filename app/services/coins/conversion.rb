module Coins
  # Approved seconds to coins, integer arithmetic only (no floats). A coin amount is always a whole number: the exact
  # units are rounded ONCE, at the very end, to the nearest whole coin, a half rounding up (7.4 -> 7, 7.5 -> 8, 7.6 -> 8).
  #
  # Exact unit: `units` = (full-rate seconds * 1000 + deflated seconds * multiplier_milli) * coins_per_hour.
  # There are UNITS_PER_COIN units in one coin (3600 s per hour * 1000 for the multiplier scale), so any amount of
  # units converts without rounding until `round_units_to_coins`.
  module Conversion
    UNITS_PER_COIN = 3_600_000

    # Half a coin must be a whole number of units for the half-up rule to stay exact.
    raise "Coins::Conversion::UNITS_PER_COIN must be even" unless UNITS_PER_COIN.even?

    module_function

    def units(full_seconds:, deflated_seconds: 0, config: Game::Config.current)
      (full_seconds * 1000 + deflated_seconds * config.deflation_multiplier_milli) * config.coins_per_hour
    end

    # The one rounding rule for coins: the nearest whole coin, a half rounding up. `scale` is for units that carry a
    # further integer factor, such as units times basis points (scale 10_000), so they are divided once, exactly.
    # Integers only: a Float or Rational is refused, so no inexact value ever reaches a coin amount.
    def round_units_to_coins(units, scale: 1)
      raise ArgumentError, "units must be an Integer, got #{units.class}" unless units.is_a?(Integer)
      raise ArgumentError, "scale must be a positive Integer" unless scale.is_a?(Integer) && scale.positive?

      per_coin = UNITS_PER_COIN * scale
      (units + per_coin / 2).div(per_coin)
    end

    # Whole coins for approved seconds at the plain rate (no deflation, no bonus), rounded as above.
    def base_coins(approved_seconds, config: Game::Config.current)
      round_units_to_coins(units(full_seconds: approved_seconds, config: config))
    end
  end
end
