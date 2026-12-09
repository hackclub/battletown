require "test_helper"

# The pure team bonus maths: no database. 10 coins per approved hour (config/game.yml coins.per_approved_hour), 5% bonus.
class Teams::BonusTest < ActiveSupport::TestCase
  HOUR = 3600
  D = ->(day) { Date.new(2026, 11, day) }
  UTC = ActiveSupport::TimeZone["UTC"]
  LONG_AGO = Time.utc(2026, 1, 1)
  THRESHOLD = 900
  BPS = 500

  # member(D[2] => 900) reads as keywords to Ruby, so date keys that arrive as keywords are merged into the seconds.
  def member(seconds = {}, joined_at: LONG_AGO, zone: UTC, **by_date)
    Teams::Bonus::Member.new(joined_at: joined_at, zone: zone, seconds_by_date: seconds.merge(by_date))
  end

  def bonus(by_date, mates, earner: member(by_date), approved: by_date.values.sum, bps: BPS, eligible: nil)
    Teams::Bonus.call(approved_seconds: approved, coded_seconds_by_date: by_date, earner: earner, teammates: mates, threshold: THRESHOLD, bps: bps,
                      eligible_dates: eligible)
  end

  test "a day a teammate also coded earns the bonus on that day's coins" do
    result = bonus({ D[2] => 4 * HOUR }, [ member(D[2] => 900) ])
    assert_equal [ D[2] ], result.matched_dates
    assert_equal 2, result.bonus_coins # 40 coins x 5% = 2
  end

  test "a day nobody else coded earns nothing" do
    result = bonus({ D[2] => 4 * HOUR }, [ member(D[3] => 4 * HOUR) ])
    assert_empty result.matched_dates
    assert_equal 0, result.bonus_coins
  end

  test "only the matched days of a ship are paid, in proportion to their own coins" do
    result = bonus({ D[2] => 2 * HOUR, D[3] => 4 * HOUR, D[4] => 4 * HOUR }, [ member(D[3] => 3600) ])
    assert_equal [ D[3] ], result.matched_dates
    assert_equal 1, result.bonus_coins # the 3rd crosses the fall: 3 hours at 10 and the falling hour at 9 = 39 coins, x 5% = 1.95, rounded down
  end

  test "the teammate needs at least the 15 minute threshold: 899 seconds is not enough, 900 is" do
    assert_equal 0, bonus({ D[2] => 4 * HOUR }, [ member(D[2] => 899) ]).bonus_coins
    assert_equal 2, bonus({ D[2] => 4 * HOUR }, [ member(D[2] => 900) ]).bonus_coins
  end

  test "one matching teammate is enough, however many others did not code" do
    mates = [ member({}), member(D[2] => 100), member(D[2] => 5 * HOUR), member(D[5] => HOUR) ]
    assert_equal [ D[2] ], bonus({ D[2] => 4 * HOUR }, mates).matched_dates
  end

  test "a second matching teammate adds nothing: the bonus is per day, not per teammate" do
    one = bonus({ D[2] => 4 * HOUR }, [ member(D[2] => HOUR) ])
    four = bonus({ D[2] => 4 * HOUR }, Array.new(4) { member(D[2] => HOUR) })
    assert_equal one.bonus_coins, four.bonus_coins
  end

  test "a team of one, or nobody else, earns nothing" do
    assert_equal 0, bonus({ D[2] => 4 * HOUR }, []).bonus_coins
  end

  test "the bonus is rounded once, down, like every bonus row (so a ship's bonuses never pass the cap)" do
    assert_equal 3, bonus({ D[2] => 7 * HOUR }, [ member(D[2] => HOUR) ]).bonus_coins # 6 h at 10 + 1 h at 8 = 68; 3.4 rounds down
    assert_equal 0, bonus({ D[2] => HOUR }, [ member(D[2] => HOUR) ]).bonus_coins # 10 coins x 5% = 0.5 rounds down
    assert_equal 0, bonus({ D[2] => HOUR }, [ member(D[2] => HOUR) ], bps: 490).bonus_coins # 10 coins x 4.9% = 0.49 rounds down
    assert_equal 1, bonus({ D[2] => 2 * HOUR }, [ member(D[2] => HOUR) ]).bonus_coins # exactly 1
  end

  test "rounds the sum of the matched days, not each day: three half coins make 1, not 0" do
    two = bonus({ D[2] => HOUR, D[3] => HOUR }, [ member(D[2] => HOUR, D[3] => HOUR) ])
    assert_equal 1, two.bonus_coins # 0.5 + 0.5
    three = bonus({ D[2] => HOUR, D[3] => HOUR, D[4] => HOUR }, [ member(D[2] => HOUR, D[3] => HOUR, D[4] => HOUR) ])
    assert_equal 1, three.bonus_coins # 1.5 rounds down to 1
  end

  test "hours on the gradient carry the eased base" do
    # 8 hours on one day, a later ship: 5 at 10 coins + the fall hour (9) + 2 at 8 coins = 75 coins; 5% = 3.75, which rounds down to 3
    assert_equal 3, bonus({ D[2] => 8 * HOUR }, [ member(D[2] => HOUR) ]).bonus_coins
  end

  test "a lowered approval (fewer approved than coded seconds) lowers the base the bonus rides on" do
    result = bonus({ D[2] => 4 * HOUR }, [ member(D[2] => HOUR) ], approved: 2 * HOUR)
    assert_equal 1, result.bonus_coins # 20 coins x 5%
  end

  test "the percentage comes from basis points" do
    assert_equal 4, bonus({ D[2] => 4 * HOUR }, [ member(D[2] => HOUR) ], bps: 1000).bonus_coins
    assert_equal 0, bonus({ D[2] => 4 * HOUR }, [ member(D[2] => HOUR) ], bps: 0).bonus_coins
  end

  test "dates outside the eligible list are never matched" do
    result = bonus({ D[2] => 4 * HOUR, D[3] => 4 * HOUR }, [ member(D[2] => HOUR, D[3] => HOUR) ], eligible: [ D[2] ])
    assert_equal [ D[2] ], result.matched_dates
  end

  # --- when each person joined ---

  test "a teammate who joined during the day is in from the next day, not that day" do
    mate = member({ D[5] => HOUR, D[6] => HOUR }, joined_at: Time.utc(2026, 11, 5, 15))
    assert_equal [ D[6] ], bonus({ D[5] => HOUR, D[6] => HOUR }, [ mate ]).matched_dates
  end

  test "joining exactly at midnight counts for that whole date, one second later does not" do
    by_date = { D[5] => HOUR }
    assert_equal [ D[5] ], bonus(by_date, [ member(by_date, joined_at: Time.utc(2026, 11, 5, 0, 0, 0)) ]).matched_dates
    assert_empty bonus(by_date, [ member(by_date, joined_at: Time.utc(2026, 11, 5, 0, 0, 1)) ]).matched_dates
  end

  test "the earner must also have been in the team for the whole date" do
    by_date = { D[5] => HOUR, D[6] => HOUR }
    earner = member(by_date, joined_at: Time.utc(2026, 11, 5, 18))
    assert_equal [ D[6] ], bonus(by_date, [ member(by_date) ], earner: earner).matched_dates
  end

  # --- time zones ---

  test "each person's join is measured against the start of the date in their own zone" do
    auckland = ActiveSupport::TimeZone["Auckland"] # UTC+13 in November: the 6th begins at 11:00 UTC on the 5th
    by_date = { D[6] => HOUR }
    on_time = member(by_date, joined_at: Time.utc(2026, 11, 5, 11), zone: auckland)
    late = member(by_date, joined_at: Time.utc(2026, 11, 5, 11, 0, 1), zone: auckland)
    assert_equal [ D[6] ], bonus(by_date, [ on_time ]).matched_dates
    assert_empty bonus(by_date, [ late ]).matched_dates
  end

  test "the start of a date follows daylight saving: the day the clocks change is still one date" do
    new_york = ActiveSupport::TimeZone["America/New_York"]
    spring = Date.new(2026, 3, 8) # 23 hours long; midnight is 05:00 UTC, the day before is EST
    fall = Date.new(2026, 11, 1)  # 25 hours long; midnight is 04:00 UTC (EDT)
    assert_equal [ spring ], bonus({ spring => HOUR }, [ member({ spring => HOUR }, joined_at: Time.utc(2026, 3, 8, 5), zone: new_york) ]).matched_dates
    assert_empty bonus({ spring => HOUR }, [ member({ spring => HOUR }, joined_at: Time.utc(2026, 3, 8, 5, 0, 1), zone: new_york) ]).matched_dates
    assert_equal [ fall ], bonus({ fall => HOUR }, [ member({ fall => HOUR }, joined_at: Time.utc(2026, 11, 1, 4), zone: new_york) ]).matched_dates
    assert_empty bonus({ fall => HOUR }, [ member({ fall => HOUR }, joined_at: Time.utc(2026, 11, 1, 4, 0, 1), zone: new_york) ]).matched_dates
  end

  test "a teammate's own local date is the one that matches" do
    # They coded on their local 10 Nov; the earner's ship day is also labelled 10 Nov: those match, whatever the clock offset.
    tokyo = ActiveSupport::TimeZone["Tokyo"]
    mate = member({ D[10] => HOUR }, zone: tokyo)
    assert_equal [ D[10] ], bonus({ D[10] => HOUR }, [ mate ]).matched_dates
  end

  # --- the formula, against ship_payout ---

  test "with every date matched the bonus equals the whole base times the bonus, rounded down" do
    by_date = { D[2] => 3 * HOUR, D[3] => 5 * HOUR }
    payout = Coins::ShipPayout.call(approved_seconds: 8 * HOUR, coded_seconds_by_date: by_date)
    result = bonus(by_date, [ member(by_date) ], approved: 8 * HOUR)
    assert_equal 75, payout.base_coins
    assert_equal Rational(payout.base_coins * BPS, 10_000).floor, result.bonus_coins # 75 coins x 5% = 3.75 -> 3
  end

  test "property: the team bonus is a whole number, the exact share rounded down once" do
    random = Random.new(5)
    300.times do
      by_date = (2..random.rand(2..6)).to_h { |day| [ D[day], random.rand(1..20_000) ] }
      approved = random.rand(1..by_date.values.sum)
      bps = random.rand(0..10_000)
      payout = Coins::ShipPayout.call(approved_seconds: approved, coded_seconds_by_date: by_date)
      exact = payout.per_date.sum(Rational(0)) do |_, row|
        Coins::Conversion.units_for_span(row[:counted_before_seconds], row[:allocated_seconds]) * bps / (Coins::Conversion::UNITS_PER_COIN * 10_000)
      end
      result = bonus(by_date, [ member(by_date.transform_values { HOUR }) ], approved: approved, bps: bps) # every date matched
      assert_equal by_date.keys, result.matched_dates
      assert_kind_of Integer, result.bonus_coins
      assert_equal exact.floor, result.bonus_coins, "#{by_date} approved #{approved} bps #{bps}"
    end
  end
end
