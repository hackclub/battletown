require "test_helper"

class Coins::ShipPayoutTest < ActiveSupport::TestCase
  D1 = Date.new(2026, 11, 1)
  D2 = Date.new(2026, 11, 2)
  D3 = Date.new(2026, 11, 3)
  HOUR = 3600

  def payout(**args) = Coins::ShipPayout.call(**{ bonus_bps_by_date: {}, hours_since_previous_ship_before_window: 0 }.merge(args))

  test "conversion is 10 coins per approved hour, rounded to the nearest whole coin at the end" do
    assert_equal 10, Coins::Conversion.base_coins(HOUR)
    assert_equal 25, Coins::Conversion.base_coins(2 * HOUR + 1800)
    assert_equal 0, Coins::Conversion.base_coins(179) # 0.497 coin rounds down
    assert_equal 1, Coins::Conversion.base_coins(180) # exactly half a coin rounds up
    assert_equal 1, Coins::Conversion.base_coins(359) # 0.997 coin rounds up (it floored to 0 before)
    assert_equal 1, Coins::Conversion.base_coins(360)
    assert_equal 0, Coins::Conversion.base_coins(0)
    assert_equal 3, Coins::Conversion.base_coins(1000) # 2.777 coins
  end

  test "a plain ship with no bonus and under the deflation threshold" do
    result = payout(approved_seconds: 5 * HOUR, coded_seconds_by_date: { D1 => 3 * HOUR, D2 => 3 * HOUR })
    assert_equal [ 50, 0, 50 ], [ result.base_coins, result.bonus_coins, result.total_coins ]
  end

  # The gradient: full rate to 5h, a straight fall to 8 an hour over 1h (6h), then flat. First ship: the same fall from 10h to 11h.
  def coins(seconds, first_ship: false) = payout(approved_seconds: seconds, coded_seconds_by_date: { D1 => seconds }, first_ship: first_ship).base_coins

  test "gradient boundaries for a normal ship: 0, 4h, 5h, 6h, 8h and 10h" do
    assert_equal 0, coins(0)
    assert_equal 40, coins(4 * HOUR)
    assert_equal 50, coins(5 * HOUR)  # the fall starts here
    assert_equal 59, coins(6 * HOUR)  # 50 + the hour that eases from 10 to 8 (9 on average)
    assert_equal 75, coins(8 * HOUR)  # 59 + 2 x 8
    assert_equal 91, coins(10 * HOUR)
  end

  test "gradient boundaries for a first ship: full rate to 10h, then the same one-hour fall" do
    assert_equal 60, coins(6 * HOUR, first_ship: true)
    assert_equal 100, coins(10 * HOUR, first_ship: true)
    assert_equal 109, coins(11 * HOUR, first_ship: true)
    assert_equal 117, coins(12 * HOUR, first_ship: true)
  end

  test "total coins are continuous across the boundaries: one second never moves the exact total by more than a second's worth" do
    [ false, true ].each do |first|
      start = Game::Config.current.deflation_start_for(first)
      full = Game::Config.current.deflation_full_for(first)
      [ start, full ].each do |edge|
        before = Coins::Conversion.units_between(0, edge - 1, first_ship: first)
        at = Coins::Conversion.units_between(0, edge, first_ship: first)
        after = Coins::Conversion.units_between(0, edge + 1, first_ship: first)
        top = 10 * 1000 # one second at the full rate, in units
        assert_operator at - before, :<=, top
        assert_operator after - at, :<=, top
        assert_operator at - before, :>=, 8 * 1000
        assert_operator after - at, :>=, 8 * 1000
        assert_operator (after - at) - (at - before), :>=, -2 # the step in the rate across a boundary is tiny, never a jump
      end
    end
  end

  test "a span that crosses the start and the end of the fall, and a span inside the fall" do
    # 4h30 to 7h: 30 min at 10 (5) + the fall hour (9) + an hour at 8 (8)
    assert_equal 22, Coins::Conversion.round_units_to_coins(Coins::Conversion.units_between(4 * HOUR + 1800, 7 * HOUR))
    # Half way through the fall the rate is 9; the second half of the hour averages 8.5, so 4.25 coins, which rounds to 4
    assert_equal Rational(17, 4) * 3_600_000, Coins::Conversion.units_between(5 * HOUR + 1800, 6 * HOUR)
    assert_equal 4, Coins::Conversion.round_units_to_coins(Coins::Conversion.units_between(5 * HOUR + 1800, 6 * HOUR))
    # the same span for a first ship is still on the full rate
    assert_equal 5, Coins::Conversion.round_units_to_coins(Coins::Conversion.units_between(5 * HOUR + 1800, 6 * HOUR, first_ship: true))
  end

  test "the same ship paid by chronological dates equals one span from the offset" do
    result = payout(approved_seconds: 9 * HOUR, coded_seconds_by_date: { D3 => 3 * HOUR, D1 => 3 * HOUR, D2 => 3 * HOUR })
    assert_equal [ 0, 3 * HOUR, 6 * HOUR ], [ D1, D2, D3 ].map { |d| result.per_date[d][:counted_before_seconds] }
    assert_equal coins(9 * HOUR), result.base_coins
  end

  test "hours already counted before the window start the gradient earlier" do
    result = payout(approved_seconds: 2 * HOUR, coded_seconds_by_date: { D1 => 2 * HOUR }, hours_since_previous_ship_before_window: 5)
    assert_equal 5 * HOUR, result.per_date[D1][:counted_before_seconds]
    assert_equal 17, result.base_coins # the fall hour (9) and an hour at 8

    already = payout(approved_seconds: HOUR, coded_seconds_by_date: { D1 => HOUR }, hours_since_previous_ship_before_window: 6)
    assert_equal 8, already.base_coins
    fractional = payout(approved_seconds: HOUR, coded_seconds_by_date: { D1 => HOUR }, hours_since_previous_ship_before_window: Rational(11, 2))
    assert_equal 19_800, fractional.per_date[D1][:counted_before_seconds]
  end

  # The cutoff: hours coded before Game::Config#deflation_from never deflate, but still count toward the ship's 5h / 10h position.
  def cutoff_payout(by_date, deflating, first_ship: false)
    payout(approved_seconds: by_date.values.sum, coded_seconds_by_date: by_date, deflating_dates: deflating, first_ship: first_ship)
  end

  test "a first ship coded wholly before the cutoff pays the full rate flat: 22.5 hours is 225 coins" do
    result = cutoff_payout({ D1 => 7 * HOUR + 1800, D2 => 8 * HOUR, D3 => 7 * HOUR }, Set.new, first_ship: true)
    assert_equal 225, result.base_coins
    assert_equal [ false, false, false ], [ D1, D2, D3 ].map { |d| result.per_date[d][:deflates] }
    assert_equal 225, cutoff_payout({ D1 => 8 * HOUR, D2 => 8 * HOUR, D3 => 6 * HOUR + 1800 }, Set.new).base_coins, "a normal ship too"
  end

  test "a ship coded wholly after the cutoff gets the gradient" do
    by_date = { D1 => 7 * HOUR + 1800, D2 => 8 * HOUR, D3 => 7 * HOUR }
    assert_equal coins(22 * HOUR + 1800), cutoff_payout(by_date, Set[ D1, D2, D3 ]).base_coins
    assert_equal 191, cutoff_payout(by_date, Set[ D1, D2, D3 ]).base_coins # 5h full (50), the fall hour (9), 16.5h at 8 (132)
    assert_equal cutoff_payout(by_date, nil).base_coins, cutoff_payout(by_date, Set[ D1, D2, D3 ]).base_coins, "no cutoff (nil) is the same as every date after it"
  end

  test "mixed: 4 old hours then 8 new ones, a 12 hour ship, pays full for the old hours and the gradient only for new time past the 5h mark" do
    result = cutoff_payout({ D1 => 4 * HOUR, D2 => 8 * HOUR }, Set[ D2 ])
    # 4h old at the full rate (40), then new time from 4h: one hour at 10, the fall hour (9), 6 hours at 8 (48): 107
    assert_equal 107, result.base_coins
    assert_equal [ false, true ], [ D1, D2 ].map { |d| result.per_date[d][:deflates] }
    assert_equal [ 0, 4 * HOUR ], [ D1, D2 ].map { |d| result.per_date[d][:counted_before_seconds] }
  end

  test "mixed: old hours that sit past the 5h mark still pay full, and the new ones after them pay the floor" do
    result = cutoff_payout({ D1 => 8 * HOUR, D2 => 4 * HOUR }, Set[ D2 ])
    assert_equal 80 + 4 * 8, result.base_coins # 8 old hours at 10, then 4 new hours at position 8 to 12: all on the floor
  end

  test "the cutoff keeps one rounding at the end and is continuous: a second either side of the cutoff date changes the total by a second's worth at most" do
    old = cutoff_payout({ D1 => 6 * HOUR, D2 => 3601 }, Set[ D2 ])
    older = cutoff_payout({ D1 => 6 * HOUR, D2 => 3601 }, Set.new)
    assert_operator older.base_coins - old.base_coins, :<=, 2
    assert_operator older.base_coins, :>=, old.base_coins
  end

  test "floats are refused for the hours offset" do
    assert_raises(ArgumentError) { payout(approved_seconds: HOUR, coded_seconds_by_date: { D1 => HOUR }, hours_since_previous_ship_before_window: 5.5) }
    assert_raises(ArgumentError) { payout(approved_seconds: HOUR, coded_seconds_by_date: { D1 => HOUR }, hours_since_previous_ship_before_window: -1) }
  end

  test "each date's bonus applies to that date's base coins only" do
    result = payout(approved_seconds: 4 * HOUR, coded_seconds_by_date: { D1 => 2 * HOUR, D2 => 2 * HOUR }, bonus_bps_by_date: { D1 => 500, D2 => 2000 })
    # 20 coins at 5% = 1.0, 20 coins at 20% = 4.0
    assert_equal [ 40, 5, 45 ], [ result.base_coins, result.bonus_coins, result.total_coins ]
    assert_equal [ 500, 2000 ], [ result.per_date[D1][:bonus_bps], result.per_date[D2][:bonus_bps] ]
  end

  test "per_date carries seconds and bps only, never a coin amount: only the totals are coins" do
    result = payout(approved_seconds: 4 * HOUR, coded_seconds_by_date: { D1 => 2 * HOUR, D2 => 2 * HOUR }, bonus_bps_by_date: { D1 => 920 })
    assert_equal %i[allocated_seconds counted_before_seconds deflates bonus_bps], result.per_date[D1].keys
  end

  test "a negative bonus is refused, so the bonus can never be negative" do
    assert_raises(ArgumentError) { payout(approved_seconds: HOUR, coded_seconds_by_date: { D1 => HOUR }, bonus_bps_by_date: { D1 => -1 }) }
  end

  test "the bonus applies to deflated base coins" do
    result = payout(approved_seconds: 7 * HOUR, coded_seconds_by_date: { D1 => 7 * HOUR }, bonus_bps_by_date: { D1 => 1000 })
    # base 67 (50 + 9 + 8), 10% = 6.7: total 73.7 rounds to 74
    assert_equal [ 67, 7, 74 ], [ result.base_coins, result.bonus_coins, result.total_coins ]
  end

  test "rounding happens once at the end: fractions from several dates add up first" do
    # Each date: 1 hour of approved time at 5.0% = 0.5 coin of bonus; three dates make 1.5 coins, which rounds (half up)
    # to 2. Rounding each date on its own would have made 3 x 1 = 3; flooring once (the old rule) made 1.
    result = payout(approved_seconds: 3 * HOUR, coded_seconds_by_date: { D1 => HOUR, D2 => HOUR, D3 => HOUR },
                    bonus_bps_by_date: { D1 => 500, D2 => 500, D3 => 500 })
    assert_equal [ 30, 2, 32 ], [ result.base_coins, result.bonus_coins, result.total_coins ]
  end

  test "a date without a bonus entry earns none" do
    result = payout(approved_seconds: HOUR, coded_seconds_by_date: { D1 => HOUR }, bonus_bps_by_date: { D2 => 2000 })
    assert_equal 0, result.bonus_coins
  end

  test "largest remainder allocation sums exactly and breaks ties towards the earlier date" do
    allocation = Coins::ShipPayout.allocate(10, { D1 => 1, D2 => 1, D3 => 1 })
    assert_equal 10, allocation.values.sum
    assert_equal [ 4, 3, 3 ], [ D1, D2, D3 ].map { |d| allocation[d] }
  end

  test "allocation is proportional to coded seconds" do
    allocation = Coins::ShipPayout.allocate(3 * HOUR, { D1 => 2 * HOUR, D2 => 4 * HOUR })
    assert_equal [ HOUR, 2 * HOUR ], [ allocation[D1], allocation[D2] ]
  end

  test "allocation gives the biggest fractional share the extra second" do
    allocation = Coins::ShipPayout.allocate(5, { D1 => 10, D2 => 20, D3 => 70 })
    # exact 0.5, 1.0, 3.5: floors 0, 1, 3, one left over goes to the biggest remainder (tie D1/D3 -> earlier D1)
    assert_equal [ 1, 1, 3 ], [ D1, D2, D3 ].map { |d| allocation[d] }
  end

  test "a date with no coded time gets nothing" do
    allocation = Coins::ShipPayout.allocate(100, { D1 => 0, D2 => 500 })
    assert_equal [ 0, 100 ], [ allocation[D1], allocation[D2] ]
  end

  test "approved seconds of zero allocate zero, even with no coded time" do
    result = payout(approved_seconds: 0, coded_seconds_by_date: { D1 => 0 })
    assert_equal [ 0, 0, 0 ], [ result.base_coins, result.bonus_coins, result.total_coins ]
    assert_equal 0, payout(approved_seconds: 0, coded_seconds_by_date: {}).total_coins
  end

  test "approved time with no coded time to allocate against is refused" do
    assert_raises(Coins::ShipPayout::NothingToAllocate) { payout(approved_seconds: 60, coded_seconds_by_date: { D1 => 0 }) }
    assert_raises(Coins::ShipPayout::NothingToAllocate) { payout(approved_seconds: 60, coded_seconds_by_date: {}) }
  end

  test "negative approved seconds are refused" do
    assert_raises(ArgumentError) { payout(approved_seconds: -1, coded_seconds_by_date: { D1 => 100 }) }
  end

  test "property: allocations always sum to the approved total and never give a date more than its share rounded up" do
    random = Random.new(20_261_113)
    200.times do
      dates = (0...random.rand(1..12)).map { |i| D1 + i }
      coded = dates.to_h { |date| [ date, random.rand(0..40_000) ] }
      coded[dates.first] += 1 if coded.values.sum.zero?
      approved = random.rand(0..coded.values.sum)
      allocation = Coins::ShipPayout.allocate(approved, coded)
      assert_equal approved, allocation.values.sum, "sum for #{coded} approved #{approved}"
      allocation.each do |date, seconds|
        assert_operator seconds, :>=, 0
        assert_operator seconds, :<=, coded.fetch(date), "never more than coded when approved <= coded"
      end
    end
  end

  test "property: payout parts are consistent for random ships" do
    random = Random.new(7)
    200.times do
      dates = (0...random.rand(1..10)).map { |i| D1 + i }
      coded = dates.to_h { |date| [ date, random.rand(1..30_000) ] }
      approved = random.rand(0..coded.values.sum)
      bonus = dates.to_h { |date| [ date, [ 0, 500, 700, 1030, 2000 ].sample(random: random) ] }
      result = payout(approved_seconds: approved, coded_seconds_by_date: coded, bonus_bps_by_date: bonus,
                      hours_since_previous_ship_before_window: random.rand(0..8))
      assert_equal approved, result.per_date.values.sum { |row| row[:allocated_seconds] }
      assert_equal result.total_coins, result.base_coins + result.bonus_coins
      assert_operator result.bonus_coins, :>=, 0
      assert_operator result.base_coins, :<=, Coins::Conversion.base_coins(approved) + 0
      assert_operator result.total_coins, :<=, Coins::Conversion.base_coins(approved) * 3
    end
  end

  test "the plain rate would be the ceiling: the gradient never pays more, and past the fall pays less" do
    approved = 8 * HOUR
    assert_operator coins(approved), :<, Coins::Conversion.base_coins(approved)
  end

  test "deflation never makes a ship worth more than the plain rate and bonus never more than the ramp cap" do
    approved = 20 * HOUR
    plain = Coins::Conversion.base_coins(approved)
    result = payout(approved_seconds: approved, coded_seconds_by_date: { D1 => approved }, bonus_bps_by_date: { D1 => 2000 })
    assert_operator result.base_coins, :<, plain
    assert_operator result.total_coins, :<=, plain * 12 / 10
  end

  test "the result is exact regardless of input order or integer-like types" do
    a = payout(approved_seconds: 12_345, coded_seconds_by_date: { D1 => 5000, D2 => 9000 })
    b = payout(approved_seconds: 12_345, coded_seconds_by_date: { D2 => 9000, D1 => 5000 })
    assert_equal a, b
  end
end
