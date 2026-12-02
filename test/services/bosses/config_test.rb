require "test_helper"

# Bosses::Config: the boss tunables from config/game.yml, validated when they are read.
class BossesConfigTest < ActiveSupport::TestCase
  GOOD = {
    slayer_seconds: 900, start_hp: 500, start_hp_per_hour: 10,
    multiplier: { step_hours: 50, bonus_percent_per_step: 10, max_bonus_percent: 100 },
    preview: { cache_seconds: 60, min_projects: 3 }
  }.freeze

  def load(**changes) = Bosses::Config.from_hash(GOOD.merge(changes))

  test "game.yml holds the launch numbers: 500 HP at 10 HP an hour is about 50 shipped hours" do
    config = Bosses::Config.current
    assert_equal 900, config.slayer_seconds
    assert_equal [ 500, 10_000 ], [ config.start_hp, config.start_hp_per_hour_milli ]
    assert_equal 50, config.start_hp * 1000 / config.start_hp_per_hour_milli
    assert_equal [ 50, 100, 1000 ], [ config.multiplier.step_hours, config.multiplier.bonus_per_step_milli, config.multiplier.max_bonus_milli ]
    assert_equal 50 * 3600, config.multiplier.step_seconds
    assert_equal [ 60, 3 ], [ config.preview.cache_seconds, config.preview.min_projects ]
  end

  test "the weekly design's afterglow setting is gone" do
    assert_not Rails.application.config_for(:game).fetch(:boss).key?(:afterglow_days)
  end

  test "percentages become thousandths and the rate becomes thousandths of an HP" do
    config = load(start_hp_per_hour: "13.5", multiplier: { step_hours: 25, bonus_percent_per_step: 5, max_bonus_percent: 50 })
    assert_equal 13_500, config.start_hp_per_hour_milli
    assert_equal [ 25, 50, 500 ], [ config.multiplier.step_hours, config.multiplier.bonus_per_step_milli, config.multiplier.max_bonus_milli ]
    assert_equal 3_333, load(start_hp_per_hour: 3.333).start_hp_per_hour_milli
    assert_equal 100, load(start_hp_per_hour: 0.1).start_hp_per_hour_milli
  end

  test "it refuses health, rates and steps that are out of range or not numbers" do
    assert_raises(ArgumentError) { load(start_hp: 0) }
    assert_raises(ArgumentError) { load(start_hp: 100_001) }
    assert_raises(ArgumentError) { load(start_hp: "lots") }
    assert_raises(ArgumentError) { load(start_hp: 1.5) }
    assert_raises(ArgumentError) { load(start_hp_per_hour: 0.05) }
    assert_raises(ArgumentError) { load(start_hp_per_hour: 1001) }
    assert_raises(ArgumentError) { load(start_hp_per_hour: 1.2345) }
    assert_raises(ArgumentError) { load(start_hp_per_hour: "fast") }
    assert_raises(ArgumentError) { load(multiplier: GOOD[:multiplier].merge(step_hours: 0)) }
    assert_raises(ArgumentError) { load(multiplier: GOOD[:multiplier].merge(bonus_percent_per_step: -1)) }
    assert_raises(ArgumentError) { load(multiplier: GOOD[:multiplier].merge(max_bonus_percent: -10)) }
    assert_raises(ArgumentError) { load(multiplier: GOOD[:multiplier].merge(bonus_percent_per_step: 2.5)) }
    assert_raises(ArgumentError) { load(preview: GOOD[:preview].merge(min_projects: 0)) }
    assert_raises(ArgumentError) { load(preview: GOOD[:preview].merge(cache_seconds: 0)) }
  end

  test "a rate of NaN or infinity (YAML's .nan and .inf) is a plain ArgumentError, not a crash from rounding" do
    [ Float::NAN, Float::INFINITY, -Float::INFINITY ].each { |bad| assert_raises(ArgumentError) { load(start_hp_per_hour: bad) } }
  end

  test "the bonus may not go past the ceiling the ship's multiplier column is sized for" do
    top = Bosses::Config::MAX_BONUS_PERCENT
    assert_equal top * 10, load(multiplier: GOOD[:multiplier].merge(max_bonus_percent: top)).multiplier.max_bonus_milli
    assert_raises(ArgumentError) { load(multiplier: GOOD[:multiplier].merge(max_bonus_percent: top + 1)) }
    assert_raises(ArgumentError) { load(multiplier: GOOD[:multiplier].merge(bonus_percent_per_step: top + 1)) }
  end

  test "it refuses a missing key" do
    assert_raises(KeyError) { Bosses::Config.from_hash(GOOD.except(:multiplier)) }
    assert_raises(KeyError) { Bosses::Config.from_hash(GOOD.except(:start_hp)) }
  end

  test "a variant can be built for a test" do
    variant = Bosses::Config.current.with(start_hp: 10)
    assert_equal 10, variant.start_hp
    assert_equal 500, Bosses::Config.current.start_hp
  end
end
