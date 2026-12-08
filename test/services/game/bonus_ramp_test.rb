require "test_helper"

class Game::BonusRampTest < ActiveSupport::TestCase
  # The table is one decimal per day. Days 3 to 13 are the line from day 2 (7.0) to day 14 (20.0), rounded half up.
  def interpolated_percent(day)
    exact = Rational(7) + Rational((day - 2) * 13, 12)
    (exact * 10 + Rational(1, 2)).floor / 10.0
  end

  test "the configured table is the straight line between day 2 and day 14, recomputed here" do
    table = Game::Config.current.ramp_bps
    assert_equal 14, table.size
    (3..13).each do |day|
      assert_equal (interpolated_percent(day) * 100).round, table[day - 1], "day #{day}"
    end
  end

  test "the anchors: day 1 is 5.0%, day 2 is 7.0%, day 14 is 20.0%" do
    assert_equal 500, Game::BonusRamp.bps(1)
    assert_equal 700, Game::BonusRamp.bps(2)
    assert_equal 2000, Game::BonusRamp.bps(14)
  end

  test "the intermediate values named in the brief" do
    assert_equal [ 810, 920, 1030, 1130 ], (3..6).map { |day| Game::BonusRamp.bps(day) }
  end

  test "days 1, 2, 3, 13, 14, 15 and 30 against the table" do
    assert_equal [ 500, 700, 810, 1890, 2000, 2000, 2000 ], [ 1, 2, 3, 13, 14, 15, 30 ].map { |day| Game::BonusRamp.bps(day) }
  end

  test "no streak earns no bonus" do
    assert_equal 0, Game::BonusRamp.bps(0)
    assert_equal 0, Game::BonusRamp.bps(-3)
  end

  test "the table never decreases" do
    table = Game::Config.current.ramp_bps
    assert_equal table.sort, table
  end

  test "config validation rejects a table with too much precision, no values or a bad multiplier" do
    base = Rails.application.config_for(:game)
    assert_raises(ArgumentError) { Game::Config.from_hash(base.deep_merge(streaks: { ramp_percent: [ 5.055 ] })) }
    assert_raises(ArgumentError) { Game::Config.from_hash(base.deep_merge(streaks: { ramp_percent: [] })) }
    assert_raises(ArgumentError) { Game::Config.from_hash(base.deep_merge(coins: { deflation_multiplier: 1.5 })) }
    assert_raises(ArgumentError) { Game::Config.from_hash(base.deep_merge(coins: { per_approved_hour: 0 })) }
  end

  test "config values come through as integers" do
    config = Game::Config.current
    assert_equal 10, config.coins_per_hour
    assert_equal 5 * 3600, config.deflation_start_seconds
    assert_equal 10 * 3600, config.first_ship_deflation_start_seconds
    assert_equal 3600, config.deflation_taper_seconds
    assert_equal 5 * 3600, config.ship_warning_seconds
    assert_equal 800, config.deflation_multiplier_milli
    assert_equal 900, config.quick_seconds
    assert_equal 3600, config.goal_seconds
    assert_equal 6 * 3600, config.grace_seconds
    assert_equal 7, config.freeze_regen_days
  end

  # Coins are always whole: the config can never bring a float into the coin arithmetic, nor a deflated rate that is a
  # fraction of a coin an hour. Checked however a Config is built, and once at boot (config/initializers/game_config.rb).
  test "config guard: the shipped game.yml gives integers only" do
    config = Game::Config.current
    numbers = config.to_h.except(:freeze_starts_available, :deflation_from).values.flatten
    assert numbers.all?(Integer), numbers.inspect
    assert_equal 8, config.deflated_coins_per_hour
  end

  test "config guard: floats are refused, whether from a direct build or a variant" do
    config = Game::Config.current
    assert_raises(ArgumentError) { config.with(coins_per_hour: 10.0) }
    assert_raises(ArgumentError) { config.with(coins_per_hour: 12.5) }
    assert_raises(ArgumentError) { config.with(deflation_multiplier_milli: 800.0) }
    assert_raises(ArgumentError) { config.with(deflation_start_seconds: 18_000.0) }
    assert_raises(ArgumentError) { config.with(ramp_bps: [ 500, 920.0 ]) }
    assert_raises(ArgumentError) { config.with(coins_per_hour: Rational(10)) }
    base = Rails.application.config_for(:game)
    assert_raises(ArgumentError) { Game::Config.from_hash(base.deep_merge(coins: { per_approved_hour: 10.0 })) }
    assert_raises(ArgumentError) { Game::Config.from_hash(base.deep_merge(coins: { deflation_start_hours: 5.5 })) }
  end

  # The deflated rate no longer has to be whole: the fall is a straight line, so a span's coins are an exact fraction rounded once at the end.
  test "config guard: the gradient needs a positive start and taper, a first ship that starts no earlier, and a multiplier in (0, 1]" do
    base = Rails.application.config_for(:game)
    config = Game::Config.current
    assert_equal Rational(15, 2), Game::Config.from_hash(base.deep_merge(coins: { deflation_multiplier: 0.75 })).deflated_coins_per_hour
    assert_equal Rational(28, 5), config.with(coins_per_hour: 7, deflation_multiplier_milli: 800).deflated_coins_per_hour
    assert_raises(ArgumentError) { config.with(deflation_taper_seconds: 0) }
    assert_raises(ArgumentError) { config.with(deflation_start_seconds: 0) }
    assert_raises(ArgumentError) { config.with(ship_warning_seconds: 0) }
    assert_raises(ArgumentError) { config.with(first_ship_deflation_start_seconds: config.deflation_start_seconds - 1) }
    assert_raises(ArgumentError) { config.with(deflation_multiplier_milli: 0) }
    assert_raises(ArgumentError) { config.with(deflation_multiplier_milli: 1001) }
    assert_equal 10 * 3600, config.deflation_start_for(true)
    assert_equal 6 * 3600, config.deflation_full_for(false)
    assert_equal 11 * 3600, config.deflation_full_for(true)
  end

  test "the cutoff is blank (no cutoff) in game.yml until set at merge time, and parses as an absolute UTC time" do
    base = Rails.application.config_for(:game)
    assert_nil Game::Config.from_hash(base.deep_merge(coins: { deflation_from: "" })).deflation_from
    assert_equal Time.utc(2026, 12, 9, 15, 30), Game::Config.from_hash(base.deep_merge(coins: { deflation_from: "2026-12-09 15:30" })).deflation_from
    assert_raises(ArgumentError) { Game::Config.from_hash(base.deep_merge(coins: { deflation_from: "tomorrow" })) }
    assert_raises(ArgumentError) { Game::Config.current.with(deflation_from: "2026-12-09") }
  end

  test "a date deflates only when the whole date starts at or after the cutoff in the player's zone" do
    config = Game::Config.current.with(deflation_from: Time.utc(2026, 12, 9, 15, 0))
    utc = Time.find_zone!("UTC")
    sydney = Time.find_zone!("Australia/Sydney") # Dec 10 00:00 there is Dec 9 13:00 UTC: before the cutoff
    dates = [ Date.new(2026, 12, 8), Date.new(2026, 12, 9), Date.new(2026, 12, 10), Date.new(2026, 12, 11) ]
    assert_equal Set[ Date.new(2026, 12, 10), Date.new(2026, 12, 11) ], config.deflating_dates(dates, utc)
    assert_equal Set[ Date.new(2026, 12, 11) ], config.deflating_dates(dates, sydney)
    assert_nil Game::Config.current.deflating_dates(dates, utc), "no cutoff: nil means every date"
  end
end
