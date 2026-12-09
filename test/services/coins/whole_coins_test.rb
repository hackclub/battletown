require "test_helper"

# Coins are always whole. Every payout is worked out exactly and rounded ONCE, at the end: the base to the nearest whole coin with
# a half rounding up (Coins::Conversion.round_units_to_coins), the bonus DOWN (floor_units_to_coins), so a bonus never pays past
# its exact amount and a ship's bonuses stay within coins.max_total_bonus_percent.
class Coins::WholeCoinsTest < ActiveSupport::TestCase
  C = Coins::Conversion
  UNIT = C::UNITS_PER_COIN
  D1 = Date.new(2026, 11, 1)
  HOUR = 3600

  # The rule, written independently of the app: the nearest integer, a half going up.
  def nearest(exact) = (exact + Rational(1, 2)).floor

  def payout(seconds, bps = 0, config: Game::Config.current)
    Coins::ShipPayout.call(approved_seconds: seconds, coded_seconds_by_date: { D1 => seconds }, bonus_bps_by_date: { D1 => bps }, config: config)
  end

  test "UNITS_PER_COIN is even, so half a coin is a whole number of units" do
    assert_predicate UNIT, :even?
  end

  test "round_units_to_coins: below a half rounds down, a half and above rounds up" do
    { 74 => 7, 75 => 8, 76 => 8, 4 => 0, 5 => 1, 0 => 0, 10 => 1, 70 => 7, 79 => 8, 125 => 13 }.each do |tenths, coins|
      assert_equal coins, C.round_units_to_coins(UNIT * tenths / 10), "#{tenths / 10.0} coins"
    end
    assert_equal 7, C.round_units_to_coins(UNIT * 15 / 2 - 1), "one unit under 7.5"
    assert_equal 8, C.round_units_to_coins(UNIT * 15 / 2), "exactly 7.5"
  end

  test "round_units_to_coins with a scale divides once by UNITS_PER_COIN x scale" do
    assert_equal 2, C.round_units_to_coins(UNIT * 10_000 * 184 / 100, scale: 10_000) # 1.84
    assert_equal 1, C.round_units_to_coins(UNIT * 10_000 * 149 / 100, scale: 10_000) # 1.49
    assert_equal 2, C.round_units_to_coins(UNIT * 10_000 * 3 / 2, scale: 10_000) # 1.5
  end

  test "round_units_to_coins takes exact numbers only: a Float is refused, a Rational is rounded once and exactly" do
    assert_raises(ArgumentError) { C.round_units_to_coins(7.5 * UNIT) }
    assert_equal 8, C.round_units_to_coins(Rational(15, 2) * UNIT)
    assert_equal 7, C.round_units_to_coins(Rational(15, 2) * UNIT - Rational(1, 1000))
    assert_raises(ArgumentError) { C.round_units_to_coins(UNIT, scale: 0) }
    assert_raises(ArgumentError) { C.round_units_to_coins(UNIT, scale: 2.0) }
  end

  test "a ship worth 7.4, 7.5 or 7.6 coins pays 7, 8 and 8" do
    assert_equal 7, payout(2664).total_coins # 7.4 coins
    assert_equal 8, payout(2700).total_coins # 7.5 coins
    assert_equal 8, payout(2736).total_coins # 7.6 coins
  end

  # Pinned examples: [seconds, bps] => [base, bonus, total].
  {
    "2h on a day-4 streak (6.7%): 20 + 1.34, the bonus rounds down to 1" => [ 7200, 670, [ 20, 1, 21 ] ],
    "1h30 on day 1 (4%): 15 + 0.6, the bonus rounds down to 0" => [ 5400, 400, [ 15, 0, 15 ] ],
    "1h on day 2 (5%): 10 + 0.5, a half bonus rounds down" => [ 3600, 500, [ 10, 0, 10 ] ],
    "45m on day 2 (5%): base 7.5 rounds up to 8, bonus 0.375 rounds down to 0" => [ 2700, 500, [ 8, 0, 8 ] ],
    "1h40 on day 3 (5.8%): base 16.67 rounds up to 17, bonus 0.97 rounds down to 0" => [ 6000, 580, [ 17, 0, 17 ] ],
    "1h15 on day 5 (7.5%): base 12.5 rounds up to 13, bonus 0.94 rounds down to 0" => [ 4500, 750, [ 13, 0, 13 ] ],
    "4h on day 8 (10%): 40 + 4, already whole" => [ 14_400, 1000, [ 40, 4, 44 ] ],
    "3h on day 14 (15%): 30 + 4.5, the bonus rounds down to 4" => [ 10_800, 1500, [ 30, 4, 34 ] ],
    "10 minutes with no bonus: 1.67" => [ 600, 0, [ 2, 0, 2 ] ]
  }.each do |label, (seconds, bps, expected)|
    test "pinned payout: #{label}" do
      result = payout(seconds, bps)
      assert_equal expected, [ result.base_coins, result.bonus_coins, result.total_coins ]
    end
  end

  test "gradient hours: 7h at 10% is 67 base (50 + 9 + 8) and a 6.7 bonus, which rounds down to 6" do
    result = payout(7 * HOUR, 1000)
    assert_equal [ 67, 6, 73 ], [ result.base_coins, result.bonus_coins, result.total_coins ]
  end

  # Property: for random ships over several dates, random bonuses (0 to 100%), random deflation offsets and several
  # coin rates, every amount is an Integer, the base is the exact base rounded to the nearest coin (half up) once, the bonus
  # is the exact bonus rounded down once (never negative, never above the exact bonus, less than a coin under it), and the
  # total is their sum.
  test "property: every payout is whole, the base rounded to the nearest coin and the bonus rounded down" do
    random = Random.new(20_261_203)
    configs = [ Game::Config.current, Game::Config.current.with(coins_per_hour: 7, deflation_multiplier_milli: 1000),
                Game::Config.current.with(coins_per_hour: 5, deflation_multiplier_milli: 600),
                Game::Config.current.with(coins_per_hour: 13, deflation_multiplier_milli: 700, deflation_start_seconds: 2 * HOUR, first_ship_deflation_start_seconds: 3 * HOUR) ]
    edge_bps = [ 0, 1, 499, 500, 501, 920, 1030, 2000, 5000, 9999, 10_000 ]
    1500.times do |i|
      config = configs[i % configs.size]
      dates = (0...random.rand(1..9)).map { |n| D1 + n }
      coded = dates.to_h { |date| [ date, random.rand(1..40_000) ] }
      approved = i < 200 ? random.rand(0..400) : random.rand(0..coded.values.sum) # small ships hit the half-coin edges
      approved = [ approved, coded.values.sum ].min
      bps = dates.to_h { |date| [ date, random.rand(3).zero? ? edge_bps.sample(random: random) : random.rand(0..10_000) ] }
      offset = random.rand(0..10)
      first = random.rand(2).zero?
      result = Coins::ShipPayout.call(approved_seconds: approved, coded_seconds_by_date: coded, bonus_bps_by_date: bps,
                                      hours_since_previous_ship_before_window: offset, first_ship: first, config: config)

      exact_base = result.per_date.sum(Rational(0)) do |_, row|
        Coins::Conversion.units_for_span(row[:counted_before_seconds], row[:allocated_seconds], first_ship: first, config: config) / UNIT
      end
      exact_total = result.per_date.sum(Rational(0)) do |_, row|
        Coins::Conversion.units_for_span(row[:counted_before_seconds], row[:allocated_seconds], first_ship: first, config: config) * (10_000 + row[:bonus_bps]) / (UNIT * 10_000)
      end
      context = "ship #{i}: approved #{approved} coded #{coded} bps #{bps} offset #{offset}"
      [ result.base_coins, result.bonus_coins, result.total_coins ].each { |amount| assert_kind_of Integer, amount, context }
      exact_bonus = exact_total - exact_base
      assert_equal nearest(exact_base), result.base_coins, context
      assert_equal exact_bonus.floor, result.bonus_coins, context
      assert_equal result.total_coins, result.base_coins + result.bonus_coins, context
      assert_operator result.bonus_coins, :>=, 0, context
      assert_operator result.bonus_coins, :<=, exact_bonus, context
      assert_operator exact_bonus - result.bonus_coins, :<, 1, context
    end
  end

  test "property: base is never above total for any whole number of units and any bps (monotonicity of the rounding)" do
    random = Random.new(42)
    2000.times do
      units = random.rand(0..UNIT * 50)
      bps = random.rand(0..10_000)
      base = C.round_units_to_coins(units)
      total = C.round_units_to_coins(units * (10_000 + bps), scale: 10_000)
      assert_operator total, :>=, base, "units #{units} bps #{bps}"
    end
  end

  test "a payout is at most half a coin above its exact value and less than a coin and a half below it" do
    random = Random.new(99)
    1000.times do
      seconds = random.rand(1..5 * HOUR) # under the start of the fall, so the exact value is plain
      bps = random.rand(0..2000)
      exact = Rational(seconds * 10 * (10_000 + bps), HOUR * 10_000)
      total = payout(seconds, bps).total_coins
      assert_operator total, :<=, exact + Rational(1, 2), "#{seconds}s at #{bps} bps"
      assert_operator total, :>, exact - Rational(3, 2), "#{seconds}s at #{bps} bps"
    end
  end

  test "floor_units_to_coins rounds down, with or without a scale; floor_with_carry carries the fraction" do
    assert_equal 7, C.floor_units_to_coins(UNIT * 79 / 10)
    assert_equal 1, C.floor_units_to_coins(UNIT * 10_000 * 199 / 100, scale: 10_000)
    assert_raises(ArgumentError) { C.floor_units_to_coins(7.5 * UNIT) }
    assert_equal [ 7, UNIT / 2 ], C.floor_with_carry(UNIT * 15 / 2)
    assert_equal [ 3, 0 ], C.floor_with_carry(UNIT * 5 / 2, carry: UNIT / 2)
    assert_raises(ArgumentError) { C.floor_with_carry(UNIT, carry: UNIT) }
  end
end
