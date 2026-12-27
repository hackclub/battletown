require "test_helper"
require_relative "../../support/bosses_helper"

# Which boss is live, and the damage of the ships on it. Damage is by `boss_id`, never by date.
class Bosses::CurrentDamageTest < ActiveSupport::TestCase
  include BossesHelper

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
    @boss = make_boss
  end

  test "live is the one boss with no end, and nil on an empty database" do
    assert_equal @boss, Bosses::Current.live
    @boss.update_columns(ended_at: Time.utc(2026, 11, 20), defeated_at: Time.utc(2026, 11, 20))
    assert_nil Bosses::Current.live
    successor = make_boss(spawned_at: Time.utc(2026, 11, 20))
    assert_equal successor, Bosses::Current.live
  end

  test "at gives the boss alive at an instant, half open at both ends, and :none outside" do
    @boss.update_columns(ended_at: Time.utc(2026, 11, 20), defeated_at: Time.utc(2026, 11, 20))
    successor = make_boss(spawned_at: Time.utc(2026, 11, 20))

    assert_equal @boss, Bosses::Current.at(Time.utc(2026, 11, 13))
    assert_equal @boss, Bosses::Current.at(Time.utc(2026, 11, 19, 23, 59, 59))
    assert_equal successor, Bosses::Current.at(Time.utc(2026, 11, 20)), "the instant a boss ends belongs to its successor"
    assert_equal :none, Bosses::Current.at(Time.utc(2026, 11, 12))
  end

  test "coding alone never damages the boss" do
    add_hours(@user, EVENT_START, 12 * HOUR)
    add_hours(@other, EVENT_START + 2, 12 * HOUR)
    assert_equal 0, Bosses::Damage.for(@boss)
  end

  test "damage sums the shipped seconds of every user's ships on the boss (x1 here, rate 1000)" do
    ship_damage(@user, 3_600, multiplier_milli: 1000)
    ship_damage(@user, 1_800, multiplier_milli: 1000)
    ship_damage(@other, 7_200, multiplier_milli: 1000)

    assert_equal 12_600, Bosses::Damage.for(@boss)
    assert_equal 12_600, Bosses::Damage.raw_seconds(@boss)
  end

  test "an approved ship counts at its approved seconds, a submitted one at its coded seconds" do
    ship_damage(@user, 3_600, status: "approved", approved_seconds: 2_700, multiplier_milli: 1000)
    ship_damage(@other, 1_000, status: "submitted", multiplier_milli: 1000)
    assert_equal 3_700, Bosses::Damage.for(@boss)
  end

  test "drafts, withdrawn and rejected ships do not damage the boss, but keep their boss for history" do
    ship_damage(@user, 3_600, status: "draft")
    withdrawn = ship_damage(@user, 3_600, status: "withdrawn")
    ship_damage(@user, 3_600, status: "rejected")
    assert_equal 0, Bosses::Damage.for(@boss)
    assert_equal @boss.id, withdrawn.boss_id

    ship_damage(@user, 600, multiplier_milli: 1000)
    assert_equal 600, Bosses::Damage.for(@boss)
  end

  test "a rejected ship that is fixed and shipped again is counted once" do
    rejected = ship_damage(@user, 3_600, status: "rejected", multiplier_milli: 1000)
    ship_damage(@user, rejected.coded_seconds, multiplier_milli: 1000)
    assert_equal 3_600, Bosses::Damage.for(@boss)
  end

  test "a ship belongs to its boss by boss_id, whatever its timestamps say" do
    @boss.update_columns(ended_at: Time.utc(2026, 11, 20), defeated_at: Time.utc(2026, 11, 20))
    successor = make_boss(spawned_at: Time.utc(2026, 11, 20))

    ship_damage(@user, 600, on: Time.utc(2026, 11, 14, 12), boss: successor, multiplier_milli: 1000) # older than the successor
    ship_damage(@user, 60, on: Time.utc(2026, 11, 25, 12), boss: @boss, multiplier_milli: 1000)      # newer than the predecessor's end
    ship_damage(@user, 6_000, on: Time.utc(2026, 11, 25, 12), boss: nil, multiplier_milli: 1000)     # a ship in no boss

    assert_equal 600, Bosses::Damage.for(successor)
    assert_equal 60, Bosses::Damage.for(@boss)
  end

  test "for_user counts only that user's ships" do
    ship_damage(@user, 3_600, multiplier_milli: 1000)
    ship_damage(@user, 600, status: "withdrawn")
    ship_damage(@other, 7_200, multiplier_milli: 1000)
    assert_equal 3_600, Bosses::Damage.for_user(@boss, @user)
    assert_equal 7_200, Bosses::Damage.for_user(@boss, @other)
    assert_equal 0, Bosses::Damage.for_user(@boss, User.create!(hca_uid: "ident!third", time_zone: "UTC"))
  end

  test "a boss nobody has hit has no damage" do
    assert_equal 0, Bosses::Damage.for(@boss)
  end
end
