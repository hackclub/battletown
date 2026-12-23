require "test_helper"
require_relative "../../support/bosses_helper"

# The defeat savepoint against an admin deleting a library picture. Spawn.after plucks the ids of the enabled pictures, then inserts the boss.
# An admin's DELETE of an UNUSED picture (the controller only refuses pictures a boss already uses, and it takes no chain lock) can land in
# between; the successor's INSERT would then break the foreign key and the whole defeat would roll back.
class Bosses::SpawnDeletedPictureTest < ActiveSupport::TestCase
  include BossesHelper

  def killed_boss_ship
    make_boss(hp: 10, hp_per_hour_milli: 1000)
    user = users(:onboarded)
    ship_damage(user, 10 * HOUR, boss: Boss.live.first)
  end

  # Deletes the picture each pick returns, as the admin's DELETE would between the pluck and the INSERT.
  def deleting_every_pick
    original = Bosses::Pool.method(:pick)
    stub_method(Bosses::Pool, :pick, lambda do |**args|
      original.call(**args).tap { |picked| BossImage.where(id: picked.first).delete_all }
    end) { yield }
  end

  test "a picture deleted between the pool pick and the insert must not lose the defeat: the successor takes the placeholder art" do
    ship = killed_boss_ship
    make_boss_image(alt: "Doomed")

    outcome = nil
    deleting_every_pick { outcome = Bosses::Assign.settle(ship) }

    assert outcome.defeated?, "the boss took 10 HP of damage on 10 HP, so its defeat must be recorded (failed=#{outcome.failed?})"
    assert_not outcome.failed?
    assert_equal 2, Boss.count
    assert_equal [ outcome.successor ], Boss.live.to_a
    assert_nil outcome.successor.boss_image_id, "no picture is left, so the built-in art"
    assert_equal outcome.boss.ended_at, outcome.successor.spawned_at
  end

  test "a deleted pick is re-picked while another picture is enabled" do
    ship = killed_boss_ship
    doomed = make_boss_image(alt: "Doomed")
    survivor = make_boss_image(alt: "Survivor")
    original = Bosses::Pool.method(:pick)
    calls = 0
    stub_method(Bosses::Pool, :pick, lambda do |**args|
      calls += 1
      picked = original.call(**args)
      BossImage.where(id: doomed.id).delete_all if calls == 1 # only the first pick is taken away
      calls == 1 ? [ doomed.id, picked.last ] : picked
    end) do
      outcome = Bosses::Assign.settle(ship)
      assert outcome.defeated?
      assert_equal survivor.id, outcome.successor.boss_image_id
    end
    assert_equal 2, calls
  end

  test "Spawn.ensure_live survives the same race" do
    killed_boss_ship
    make_boss_image
    deleting_every_pick { assert Bosses::Spawn.ensure_live }
    assert_equal 2, Boss.count
    assert_equal 1, Boss.live.count
  end
end
