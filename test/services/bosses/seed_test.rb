require "test_helper"

# First boot: the settings row, the default silly names once, and boss 1 through the same spawn path as every other.
class Bosses::SeedTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 12, 1, 12)

  test "on an empty database it creates the settings, about 30 default names and boss 1 at 500 HP and 10 HP an hour" do
    result = Bosses::Seed.call(now: NOW)

    assert_equal Bosses::DefaultNames.all.size, result.names_added
    assert_operator BossName.count, :>=, 25
    setting = BossSetting.find(BossSetting::ID)
    assert_equal [ 500, 10_000 ], [ setting.next_hp, setting.next_hp_per_hour_milli ]
    assert_not_nil setting.names_seeded_at

    boss = result.boss
    assert_equal [ 1, 500, 10_000, NOW ], [ boss.number, boss.hp, boss.hp_per_hour_milli, boss.spawned_at ]
    assert_includes BossName.pluck(:name), boss.name
    assert_equal [ boss ], Boss.live.to_a
  end

  test "running it again changes nothing" do
    Bosses::Seed.call(now: NOW)
    assert_no_difference [ "Boss.count", "BossName.count" ] do
      result = Bosses::Seed.call(now: NOW + 1.hour)
      assert_equal 0, result.names_added
      assert_nil result.boss
    end
  end

  test "a name staff deleted never comes back" do
    Bosses::Seed.call(now: NOW)
    removed = BossName.first
    removed.destroy!
    Bosses::Seed.call(now: NOW)
    assert_not_includes BossName.pluck(:name), removed.name
  end

  test "staff's own list is not touched, and the defaults are not added again once seeded" do
    BossSetting.current.update_columns(names_seeded_at: Time.utc(2026, 11, 1))
    BossName.create!(name: "Staff's Own")
    Bosses::Seed.call(now: NOW)
    assert_equal [ "Staff's Own" ], BossName.pluck(:name)
  end

  test "default names that staff already have are skipped, not duplicated" do
    first = Bosses::DefaultNames.all.first
    BossName.create!(name: first.upcase)
    result = Bosses::Seed.call(now: NOW)
    assert_equal Bosses::DefaultNames.all.size - 1, result.names_added
    assert_equal 1, BossName.where("lower(name) = ?", first.downcase).count
  end

  test "an existing boss is left exactly as it is" do
    boss = Boss.create!(name: "Edited", hp: 77, hp_per_hour_milli: 3_000, number: 1, spawned_at: Time.utc(2026, 11, 13))
    result = Bosses::Seed.call(now: NOW)
    assert_nil result.boss
    assert_equal [ "Edited", 77, 3_000 ], boss.reload.then { |fresh| [ fresh.name, fresh.hp, fresh.hp_per_hour_milli ] }
    assert_equal 1, Boss.count
  end

  test "the default names are plain, within the length a boss may have and unique ignoring case" do
    names = Bosses::DefaultNames.all
    assert_equal names.map(&:downcase).uniq.size, names.size
    assert(names.all? { |name| Boss::NAME_LENGTH.cover?(name.length) })
    assert_includes names, "Sir Segfault the Unhandled"
  end

  test "prepare alone makes the settings and names but no boss (the cutover spawns through ensure_live)" do
    Bosses::Seed.prepare
    assert_equal 0, Boss.count
    assert_operator BossName.count, :>, 0
  end
end
