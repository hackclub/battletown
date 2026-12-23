require "test_helper"
require_relative "../../support/bosses_helper"

# The unit and the arithmetic: HP-seconds, each ship's seconds times the multiplier it was stamped with, floored once over the sum.
class Bosses::DamageTest < ActiveSupport::TestCase
  include BossesHelper

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
    @boss = make_boss(hp: 500, hp_per_hour_milli: 10_000)
  end

  test "a ship deals its seconds times its multiplier: 5 hours at 10 HP an hour is 50 HP" do
    ship_damage(@user, 5 * HOUR, multiplier_milli: 10_000)
    assert_equal 50 * HOUR, Bosses::Damage.for(@boss)
    assert_equal 50, Bosses::BossMath.to_hp(Bosses::Damage.for(@boss))
    assert_equal 5 * HOUR, Bosses::Damage.raw_seconds(@boss), "the raw hours are what was shipped"
  end

  test "ships stamped with different multipliers each deal their own" do
    ship_damage(@user, HOUR, multiplier_milli: 10_000)
    ship_damage(@other, HOUR, multiplier_milli: 14_000)
    assert_equal 24 * HOUR, Bosses::Damage.for(@boss)
  end

  test "the floor is taken once over the whole sum, not per ship" do
    # 1 second at 1.999 is 1.999 HP-seconds: two of them are 3.998 -> 3, whereas flooring each ship would give 2.
    2.times { |index| ship_damage(index.zero? ? @user : @other, 1, multiplier_milli: 1_999) }
    assert_equal 3, Bosses::Damage.for(@boss)
  end

  test "a sum that would overflow a 32-bit integer is still exact" do
    # 200 hours (720_000 s) at 14_000 milli is 10_080_000_000 before the division.
    ship_damage(@user, 200 * HOUR, multiplier_milli: 14_000)
    assert_equal 200 * HOUR * 14, Bosses::Damage.for(@boss)
  end

  test "a reviewer lowering the approved hours lowers the damage, the multiplier on the ship stays" do
    ship = ship_damage(@user, 10 * HOUR, status: "approved", approved_seconds: 10 * HOUR, multiplier_milli: 12_000)
    assert_equal 120 * HOUR, Bosses::Damage.for(@boss)

    Ship.where(id: ship.id).update_all(approved_seconds: 5 * HOUR)
    assert_equal 60 * HOUR, Bosses::Damage.for(@boss)
    assert_equal 12_000, ship.reload.damage_multiplier_milli
  end

  test "for_user plus everyone else is the total" do
    ship_damage(@user, HOUR, multiplier_milli: 11_000)
    ship_damage(@other, 2 * HOUR, multiplier_milli: 11_000)
    assert_equal 11 * HOUR, Bosses::Damage.for_user(@boss, @user)
    assert_equal 33 * HOUR, Bosses::Damage.for(@boss)
  end

  test "the damage query is one aggregate and never reads a name" do
    ship_damage(@user, HOUR)
    sql = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| sql << payload[:sql] if payload[:sql].include?("ships") }
    Bosses::Damage.for(@boss)
    ActiveSupport::Notifications.unsubscribe(subscriber)
    assert_equal 1, sql.size
    assert_match(/SUM\(/, sql.first)
    assert_no_match(/users|projects/, sql.first)
  end
end
