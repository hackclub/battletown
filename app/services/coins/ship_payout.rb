module Coins
  # Pure payout for one approved ship: no database, no clock, integers only.
  #
  # 1. The approved seconds are allocated to the local dates of the ship window in proportion to the seconds coded on
  #    each date, by largest remainder (ties go to the earlier date), so the allocations always sum to exactly the
  #    approved seconds.
  # 2. Deflation (coins only, never boss damage): a gradient. Counting chronologically, each date's seconds are the next span of
  #    seconds since the previous ship, and earn the exact integral of the rate over that span (Coins::Conversion.units_between:
  #    full rate, a straight fall over the taper, then the floor rate). The count starts at
  #    `hours_since_previous_ship_before_window` (hours already counted before this window). `first_ship` moves the start of the fall
  #    later (a project's first ship). A ship already paid is never recomputed; a pending ship pays under the rule in force when approved.
  #    `deflating_dates` (nil = all) are the dates whose hours can deflate: a date coded before the cutoff (Game::Config#deflation_from) is
  #    in no set, always pays the full rate, yet still counts toward the thresholds (its seconds are part of the ship's position).
  # 3. Each date's base coins get that date's bonus_bps (a date missing from bonus_bps_by_date earns no bonus).
  #
  # Everything stays in exact units (see Conversion) and is rounded ONCE at the end to the nearest whole coin, a half
  # rounding up (Conversion.round_units_to_coins): base_coins is the rounded whole base, total_coins the rounded base
  # plus bonus, and bonus_coins is the difference. It is never negative: bonus units are never negative (a negative
  # bps is refused), so the exact total is at least the exact base, and rounding to nearest never reverses that order
  # (round(base) is round(base * 10_000 / 10_000), the same rule on a number that is not larger). per_date holds the
  # seconds (and where the date starts in the ship's count) and the bps behind the payout, never a coin amount: only the totals are coins.
  module ShipPayout
    class NothingToAllocate < ArgumentError; end

    Result = Data.define(:base_coins, :bonus_coins, :total_coins, :per_date)

    module_function

    # hours_since_previous_ship_before_window: whole or fractional hours as an Integer or Rational (Rational(seconds,
    # 3600) for an exact value). Floats are refused so no float ever enters the arithmetic.
    def call(approved_seconds:, coded_seconds_by_date:, bonus_bps_by_date: {}, hours_since_previous_ship_before_window: 0, first_ship: false, deflating_dates: nil, config: Game::Config.current)
      approved = Integer(approved_seconds)
      raise ArgumentError, "approved_seconds must not be negative" if approved.negative?

      allocation = allocate(approved, coded_seconds_by_date)
      counted = threshold_offset_seconds(hours_since_previous_ship_before_window)
      base_units_total = 0
      weighted_total = 0
      per_date = {}

      allocation.sort_by { |date, _| date }.each do |date, seconds|
        before = counted
        counted += seconds
        bps = Integer(bonus_bps_by_date.fetch(date, 0))
        raise ArgumentError, "bonus_bps must not be negative, got #{bps} for #{date}" if bps.negative?

        deflate = deflating_dates.nil? || deflating_dates.include?(date)
        units = Conversion.units_for_span(before, seconds, first_ship: first_ship, deflate: deflate, config: config)
        base_units_total += units
        weighted_total += units * bps
        per_date[date] = { allocated_seconds: seconds, counted_before_seconds: before, deflates: deflate, bonus_bps: bps }
      end

      base = Conversion.round_units_to_coins(base_units_total)
      total = Conversion.round_units_to_coins(base_units_total * 10_000 + weighted_total, scale: 10_000)
      Result.new(base_coins: base, bonus_coins: total - base, total_coins: total, per_date: per_date.freeze)
    end

    # { date => seconds } summing exactly to `approved`, proportional to the coded seconds.
    def allocate(approved, coded_seconds_by_date)
      coded = coded_seconds_by_date.to_h { |date, seconds| [ date, [ Integer(seconds), 0 ].max ] }
      return coded.transform_values { 0 } if approved.zero?

      total = coded.values.sum
      raise NothingToAllocate, "no coded seconds to allocate #{approved} approved seconds against" if total.zero?

      shares = coded.to_h { |date, seconds| [ date, approved * seconds ] }
      allocated = shares.transform_values { |share| share.div(total) }
      leftover = approved - allocated.values.sum
      shares.sort_by { |date, share| [ -(share % total), date ] }.first(leftover).each { |date, _| allocated[date] += 1 }
      allocated
    end

    def threshold_offset_seconds(hours)
      raise ArgumentError, "hours must be an Integer or Rational, not a Float" if hours.is_a?(Float)

      seconds = (Rational(hours) * 3600).floor
      raise ArgumentError, "hours_since_previous_ship_before_window must not be negative" if seconds.negative?

      seconds
    end
  end
end
