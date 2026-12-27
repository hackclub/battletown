require "test_helper"
require_relative "../../support/bosses_helper"

# The one formula: base times (1 + bonus), the bonus growing with last week's shipped hours. The table is the spec (plan 11.2); config is
# injected (step 50 h, +10% a step, at most +100%) so editing game.yml does not move it.
class Bosses::MultiplierTest < ActiveSupport::TestCase
  include BossesHelper

  CONFIG = Bosses::Config.current.with(multiplier: Bosses::Config::Multiplier.new(step_hours: 50, bonus_per_step_milli: 100, max_bonus_milli: 1000))
  M = Bosses::Multiplier

  # last week shipped (seconds), bonus (thousandths of the base), then the multiplier for a base of 10, 1 and 0.5 HP an hour.
  TABLE = {
    "nothing" => [ 0, 0, 10_000, 1_000, 500 ],
    "49 h 59 m 59 s" => [ (50 * HOUR) - 1, 0, 10_000, 1_000, 500 ],
    "50 h exactly" => [ 50 * HOUR, 100, 11_000, 1_100, 550 ],
    "99 h 59 m 59 s" => [ (100 * HOUR) - 1, 100, 11_000, 1_100, 550 ],
    "100 h" => [ 100 * HOUR, 200, 12_000, 1_200, 600 ],
    "200 h" => [ 200 * HOUR, 400, 14_000, 1_400, 700 ],
    "500 h" => [ 500 * HOUR, 1000, 20_000, 2_000, 1_000 ],
    "5,000 h, capped" => [ 5_000 * HOUR, 1000, 20_000, 2_000, 1_000 ]
  }.freeze

  test "the formula table: bonus and multiplier for three base rates" do
    TABLE.each do |label, (seconds, bonus, ten, one, half)|
      assert_equal bonus, M.bonus_milli(seconds, CONFIG), "#{label}: bonus"
      assert_equal ten, M.for_base(base_milli: 10_000, last_week_seconds: seconds, config: CONFIG), "#{label}: base 10"
      assert_equal one, M.for_base(base_milli: 1_000, last_week_seconds: seconds, config: CONFIG), "#{label}: base 1"
      assert_equal half, M.for_base(base_milli: 500, last_week_seconds: seconds, config: CONFIG), "#{label}: base 0.5"
    end
  end

  test "a base that does not divide evenly rounds DOWN to a thousandth" do
    assert_equal 3_666, M.for_base(base_milli: 3_333, last_week_seconds: 50 * HOUR, config: CONFIG) # 3333 * 1100 / 1000 = 3666.3
    assert_equal 100, M.for_base(base_milli: 100, last_week_seconds: 0, config: CONFIG)
    assert_equal 119, M.for_base(base_milli: 109, last_week_seconds: 50 * HOUR, config: CONFIG) # 109 * 1100 / 1000 = 119.9
  end

  test "it never goes down as the hours go up, and never past the base times one plus the cap" do
    previous = 0
    (0..6_000).step(7) do |hours|
      current = M.for_base(base_milli: 10_000, last_week_seconds: hours * HOUR, config: CONFIG)
      assert_operator current, :>=, previous, "#{hours} h"
      assert_operator current, :<=, 20_000, "#{hours} h"
      previous = current
    end
    assert_equal 20_000, previous
  end

  test "the cap is a factor over the base, so a new base keeps the proportions" do
    assert_equal 2.0, M.for_base(base_milli: 1_000, last_week_seconds: 9_999 * HOUR, config: CONFIG) / 1_000.0
    assert_equal 2.0, M.for_base(base_milli: 700, last_week_seconds: 9_999 * HOUR, config: CONFIG) / 700.0
  end

  test "another config gives its own table" do
    config = Bosses::Config.current.with(multiplier: Bosses::Config::Multiplier.new(step_hours: 25, bonus_per_step_milli: 50, max_bonus_milli: 500))
    assert_equal 10_000, M.for_base(base_milli: 10_000, last_week_seconds: (25 * HOUR) - 1, config: config)
    assert_equal 10_500, M.for_base(base_milli: 10_000, last_week_seconds: 25 * HOUR, config: config)
    assert_equal 11_000, M.for_base(base_milli: 10_000, last_week_seconds: 50 * HOUR, config: config)
    assert_equal 15_000, M.for_base(base_milli: 10_000, last_week_seconds: 250 * HOUR, config: config)
    assert_equal 15_000, M.for_base(base_milli: 10_000, last_week_seconds: 9_000 * HOUR, config: config)
  end

  test "a bad config is refused when it is loaded, so the formula never divides by zero" do
    assert_raises(ArgumentError) do
      Bosses::Config.from_hash(Rails.application.config_for(:game).fetch(:boss).merge(multiplier: { step_hours: 0, bonus_percent_per_step: 10, max_bonus_percent: 100 }))
    end
    assert_raises(ArgumentError) do
      Bosses::Config.from_hash(Rails.application.config_for(:game).fetch(:boss).merge(multiplier: { step_hours: 50, bonus_percent_per_step: -5, max_bonus_percent: 100 }))
    end
  end

  test "a negative total counts as nothing" do
    assert_equal 0, M.bonus_milli(-5 * HOUR, CONFIG)
  end

  test "default config: 200 hours last week is +40%, 10 HP an hour becomes 14" do
    assert_equal 14_000, M.for_base(base_milli: 10_000, last_week_seconds: 200 * HOUR)
  end

  # ---- Multiplier.for: the boss's own base and the frozen week figure ----

  def ship_in_previous_week(seconds, status: "submitted", on: Time.utc(2026, 11, 17, 12), approved_seconds: nil)
    ship_damage(users(:onboarded), seconds, on: on, status: status, approved_seconds: approved_seconds, boss: nil)
  end

  test "for(boss, at:) reads the previous week's shipped hours and the boss's own base, not the current setting" do
    boss = make_boss(hp_per_hour_milli: 10_000)
    BossSetting.current.update!(next_hp_per_hour_milli: 50_000) # staff changed the next boss's rate: this boss keeps its own
    ship_in_previous_week(100 * HOUR)

    travel_to(Time.utc(2026, 11, 24, 12)) do
      assert_equal 12_000, M.for(boss, at: Time.utc(2026, 11, 24, 12), config: CONFIG)
    end
  end

  test "the first week of the event has no previous week, so the multiplier is the base" do
    boss = make_boss
    ship_in_previous_week(500 * HOUR, on: Time.utc(2026, 11, 10, 12)) # before the event
    travel_to(Time.utc(2026, 11, 14, 12)) do
      assert_equal 10_000, M.for(boss, at: Time.utc(2026, 11, 14, 12), config: CONFIG)
    end
  end

  test "Thursday 23:59:59 UTC and Friday 00:00:00 UTC read different previous weeks" do
    boss = make_boss
    ship_in_previous_week(100 * HOUR, on: Time.utc(2026, 11, 13, 12)) # week 1 (Nov 13-19)
    ship_in_previous_week(50 * HOUR, on: Time.utc(2026, 11, 20, 12))  # week 2 (Nov 20-26)

    travel_to(Time.utc(2026, 12, 5, 12)) do
      assert_equal 12_000, M.for(boss, at: Time.utc(2026, 11, 26, 23, 59, 59), config: CONFIG), "still week 2: week 1's 100 h"
      assert_equal 11_000, M.for(boss, at: Time.utc(2026, 11, 27, 0, 0, 0), config: CONFIG), "week 3: week 2's 50 h"
    end
  end

  test "the same ship after the figure is frozen gets the same multiplier even if last week's hours are lowered" do
    boss = make_boss
    first = ship_in_previous_week(100 * HOUR, status: "approved", approved_seconds: 100 * HOUR)
    travel_to(Time.utc(2026, 11, 24, 12)) do
      before = M.for(boss, at: Time.utc(2026, 11, 24, 12), config: CONFIG)
      assert_equal 12_000, before

      Ship.where(id: first.id).update_all(approved_seconds: 1 * HOUR) # a reviewer lowers it afterwards
      assert_equal before, M.for(boss, at: Time.utc(2026, 11, 24, 13), config: CONFIG), "the week's figure is frozen"
    end
  end

  # ---- end to end: what a ship deals ----

  test "damage of a ship is its seconds times its multiplier: base 10 and 5 hours is 50 HP, base 1 is 5 HP, 3600 s at 11 is 11 HP" do
    ten = make_boss(hp_per_hour_milli: 10_000)
    ship_damage(users(:onboarded), 5 * HOUR, multiplier_milli: M.for_base(base_milli: ten.hp_per_hour_milli, last_week_seconds: 0, config: CONFIG))
    assert_equal 50, Bosses::BossMath.to_hp(Bosses::Damage.for(ten))
    ten.update_columns(ended_at: Time.utc(2026, 11, 14), defeated_at: Time.utc(2026, 11, 14))

    one = make_boss(hp_per_hour_milli: 1_000)
    ship_damage(users(:onboarded), 5 * HOUR, multiplier_milli: M.for_base(base_milli: one.hp_per_hour_milli, last_week_seconds: 0, config: CONFIG))
    assert_equal 5, Bosses::BossMath.to_hp(Bosses::Damage.for(one))
    one.update_columns(ended_at: Time.utc(2026, 11, 15), defeated_at: Time.utc(2026, 11, 15))

    bonus = make_boss(hp_per_hour_milli: 11_000)
    ship_damage(users(:onboarded), HOUR, multiplier_milli: 11_000)
    assert_equal 11 * 3600, Bosses::Damage.for(bonus)
  end
end
