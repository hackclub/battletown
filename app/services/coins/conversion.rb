module Coins
  # Approved seconds to coins, exact arithmetic only (Integer and Rational, never a Float). A coin amount is always a whole
  # number: the exact units are rounded ONCE, at the very end, to the nearest whole coin, a half rounding up (7.4 -> 7, 7.5 -> 8,
  # 7.6 -> 8).
  #
  # The one rate function. For the seconds since the previous ship (t), the coins an hour are the full rate P (coins.per_approved_hour)
  # until S (the gradient's start), then fall in a straight line over D (the taper) to P x m (m = the multiplier), then stay there.
  # `units_between(from, to)` is the exact integral of that rate over the seconds from `from` to `to`, in units of
  # coins / (3600 x 1000): at the full rate one second is P x 1000 units, so UNITS_PER_COIN units make one coin. Across the taper the
  # integral has a fraction (the x^2 / 2D term), so units are always a Rational: it is exact, never rounded before `round_units_to_coins`.
  # Total coins are continuous in the hours: no boundary (S, S + D) makes the total jump.
  # EVERY place that turns seconds since the previous ship into coins calls `units_between` (the ship payout, the quest and team
  # bonuses, the prize pace): there is no second copy of this maths. The only caller that knows the ship is the project's first
  # passes `first_ship: true`, which moves S later (Game::Config#deflation_start_for).
  module Conversion
    UNITS_PER_COIN = 3_600_000

    # Half a coin must be a whole number of units for the half-up rule to stay exact.
    raise "Coins::Conversion::UNITS_PER_COIN must be even" unless UNITS_PER_COIN.even?

    module_function

    # Exact units for the span [from_seconds, to_seconds] of seconds since the previous ship (an Integer or Rational).
    def units_between(from_seconds, to_seconds, first_ship: false, config: Game::Config.current)
      raise ArgumentError, "to_seconds must not be before from_seconds" if to_seconds < from_seconds
      raise ArgumentError, "seconds must not be negative" if from_seconds.negative?
      [ from_seconds, to_seconds ].each { |value| raise ArgumentError, "seconds must be an Integer or Rational, not #{value.class}" unless value.is_a?(Integer) || value.is_a?(Rational) }

      Rational(cumulative(to_seconds, first_ship, config) - cumulative(from_seconds, first_ship, config))
    end

    # Units for `seconds` of time that starts `offset` seconds after the previous ship.
    # `deflate: false` is for time coded before the gradient's cutoff (Game::Config#deflation_from): it still occupies its place in the ship
    # (the next span starts after it) but pays the full rate. Every caller that turns a span into coins goes through here.
    def units_for_span(offset_seconds, seconds, first_ship: false, deflate: true, config: Game::Config.current)
      return Rational(seconds * 1000 * config.coins_per_hour) unless deflate

      units_between(offset_seconds, offset_seconds + seconds, first_ship: first_ship, config: config)
    end

    # The rate in coins an hour (exact Rational) at `seconds` since the previous ship: what an hour coded right then earns.
    def coins_per_hour_at(seconds, first_ship: false, config: Game::Config.current)
      start = config.deflation_start_for(first_ship)
      taper = config.deflation_taper_seconds
      floor = config.deflated_coins_per_hour
      return Rational(config.coins_per_hour) if seconds <= start
      return floor if seconds >= start + taper

      config.coins_per_hour - (config.coins_per_hour - floor) * Rational(seconds - start, taper)
    end

    # The integral from 0 to t of the rate x 1000 (so a unit is a coin / 3_600_000).
    def cumulative(time, first_ship, config)
      per_hour = config.coins_per_hour
      milli = config.deflation_multiplier_milli
      start = config.deflation_start_for(first_ship)
      taper = config.deflation_taper_seconds
      return per_hour * 1000 * time if time <= start

      full_rate_part = per_hour * 1000 * start
      into_taper = [ time, start + taper ].min - start
      taper_part = per_hour * (1000 * into_taper - Rational((1000 - milli) * into_taper * into_taper, 2 * taper))
      past_taper = [ time - (start + taper), 0 ].max
      full_rate_part + taper_part + per_hour * milli * past_taper
    end
    private_class_method :cumulative

    # The one rounding rule for coins: the nearest whole coin, a half rounding up. `scale` is for units that carry a
    # further integer factor, such as units times basis points (scale 10_000), so they are divided once, exactly.
    # Exact numbers only: an Integer or a Rational. A Float is refused, so no inexact value ever reaches a coin amount.
    def round_units_to_coins(units, scale: 1)
      raise ArgumentError, "units must be an Integer or Rational, got #{units.class}" unless units.is_a?(Integer) || units.is_a?(Rational)
      raise ArgumentError, "scale must be a positive Integer" unless scale.is_a?(Integer) && scale.positive?

      per_coin = UNITS_PER_COIN * scale
      ((units + Rational(per_coin, 2)) / per_coin).floor
    end

    # Whole coins for approved seconds at the plain rate (no deflation, no bonus), rounded as above.
    def base_coins(approved_seconds, config: Game::Config.current)
      round_units_to_coins(approved_seconds * 1000 * config.coins_per_hour)
    end
  end
end
