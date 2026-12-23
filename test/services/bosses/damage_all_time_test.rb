require "test_helper"
require_relative "../../support/profiles_helper"

# The two sums a profile adds to Bosses::Damage: a person's RAW hours shipped over every boss, and the bosses they earned the slayer badge on.
class BossesDamageAllTimeTest < ActiveSupport::TestCase
  include ProfilesHelper

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
    @first = make_boss(spawned_at: Time.utc(2026, 11, 13), defeated_at: Time.utc(2026, 11, 15))
    @second = make_boss(spawned_at: Time.utc(2026, 11, 15), defeated_at: Time.utc(2026, 11, 17))
    @third = make_boss(spawned_at: Time.utc(2026, 11, 17))
  end

  test "all-time is the raw hours of the person's submitted and approved ships on any boss, at approved hours, never multiplied" do
    ship_damage(@user, 3600, boss: @first, multiplier_milli: 10_000)
    ship_damage(@user, 7200, boss: @third, status: "approved", approved_seconds: 1800, multiplier_milli: 14_000)
    ship_damage(@user, 9999, boss: @second, status: "draft")
    ship_damage(@user, 9999, boss: @second, status: "rejected")
    ship_damage(@user, 9999, boss: @second, status: "withdrawn")
    ship_damage(@user, 600, boss: nil) # a ship from before the chain with no boss still counts
    ship_damage(@other, 5000, boss: @second)
    assert_equal 3600 + 1800 + 600, Bosses::Damage.all_time_for_user(@user)
    assert_equal 5000, Bosses::Damage.all_time_for_user(@other)
    assert_equal 0, Bosses::Damage.all_time_for_user(User.new(id: 0))
  end

  test "bosses slain counts fallen bosses where the person's own RAW shipped seconds on that boss reach the slayer mark" do
    mark = Bosses::Config.current.slayer_seconds
    ship_damage(@user, mark, boss: @first, multiplier_milli: 1000)         # exactly the mark, boss fell
    ship_damage(@user, mark - 1, boss: @second, multiplier_milli: 1000)    # one second short
    ship_damage(@user, mark, boss: @third, multiplier_milli: 1000)         # boss still standing
    assert_equal 1, Bosses::Damage.slain_count(@user)

    ship_damage(@user, 1, boss: @second) # the second now reaches it, from two ships
    assert_equal 2, Bosses::Damage.slain_count(@user)
    assert_equal 0, Bosses::Damage.slain_count(@other)
  end

  test "the multiplier never counts toward the slayer mark" do
    mark = Bosses::Config.current.slayer_seconds
    ship_damage(@user, mark - 1, boss: @first, multiplier_milli: 50_000)
    assert_equal 0, Bosses::Damage.slain_count(@user)
  end

  test "a ship submitted after a defeat belongs to the successor, so the badge needs a ship before the kill" do
    mark = Bosses::Config.current.slayer_seconds
    ship_damage(@user, mark, boss: @second, on: @first.ended_at + 1.minute) # lands on the boss that took over
    assert_equal 1, Bosses::Damage.slain_count(@user)
    assert_equal 0, Bosses::Damage.slain_count(@other)
    assert_equal 0, Bosses::Damage.for(@first)
  end

  test "withdrawn and rejected ships do not earn the badge" do
    mark = Bosses::Config.current.slayer_seconds
    ship_damage(@user, mark, boss: @first, status: "withdrawn")
    ship_damage(@user, mark, boss: @first, status: "rejected")
    assert_equal 0, Bosses::Damage.slain_count(@user)
  end

  test "slain count is one query" do
    ship_damage(@user, 1000, boss: @first)
    assert_equal 1, count_queries { Bosses::Damage.slain_count(@user) }
  end
end
