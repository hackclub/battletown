require "test_helper"
require_relative "../../support/bosses_helper"

# A boss falls while staff have no enabled picture and no name in the lists (a new deploy, or everything deleted): the defeat must still be
# recorded, and the successor takes the built-in art and "Boss N".
class Bosses::EmptyPoolDefeatTest < ActiveSupport::TestCase
  include BossesHelper

  setup do
    BossName.delete_all
    BossImage.delete_all
  end

  test "a ship that kills the boss records the defeat and spawns a successor from empty pools" do
    boss = make_boss(hp: 10, hp_per_hour_milli: 1000, name: "Last One")
    ship = ship_damage(users(:onboarded), 10 * HOUR, boss: boss)

    outcome = Bosses::Assign.settle(ship)

    assert outcome.defeated?
    assert_not outcome.failed?
    successor = outcome.successor
    assert_equal [ 2, "Boss 2", nil ], [ successor.number, successor.name, successor.boss_image_id ]
    assert_equal [ successor ], Boss.live.to_a
    assert_equal [ boss.reload.ended_at, boss.defeated_at ], [ successor.spawned_at, boss.ended_at ]
  end

  test "the hourly ensure_live heals an unrecorded defeat the same way" do
    boss = make_boss(hp: 10, hp_per_hour_milli: 1000)
    ship_damage(users(:onboarded), 10 * HOUR, boss: boss)

    spawned = Bosses::Spawn.ensure_live

    assert_equal [ 2, "Boss 2", nil ], [ spawned.number, spawned.name, spawned.boss_image_id ]
    assert_not_nil boss.reload.defeated_at
  end

  test "the chain starts from nothing with empty pools: Boss 1" do
    assert_difference "Boss.count", 1 do
      Bosses::Spawn.ensure_live
    end
    assert_equal "Boss 1", Boss.live.sole.name
  end
end
