require "test_helper"
require_relative "../../support/bosses_helper"

# The chain: a successor is created from the pools and the settings, and ensure_live heals every state the chain can be left in.
class Bosses::SpawnTest < ActiveSupport::TestCase
  include BossesHelper

  NOW = Time.utc(2026, 11, 20, 12)

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
  end

  def defeat(boss, at: NOW - 1.hour) = boss.update_columns(defeated_at: at, ended_at: at)

  # ---- after ----

  test "after copies a name, a picture, the health and the base rate from the pools and the settings, at full health" do
    image = make_boss_image
    BossName.create!(name: "Madame Memory Leak")
    BossSetting.current.update!(next_hp: 800, next_hp_per_hour_milli: 12_500)
    fallen = make_boss(hp: 10)
    defeat(fallen, at: NOW)

    boss = Bosses::Spawn.after(fallen, at: NOW)

    assert_equal [ 2, "Madame Memory Leak", image.id, 800, 12_500, NOW ], [ boss.number, boss.name, boss.boss_image_id, boss.hp, boss.hp_per_hour_milli, boss.spawned_at ]
    assert_predicate boss, :live?
    assert_equal 0, Bosses::Damage.for(boss), "no overflow: the successor starts at full health"
  end

  test "after starts the chain from nothing: boss 1, from the config numbers, named Boss 1 when the list is empty" do
    boss = Bosses::Spawn.after(nil, at: NOW)
    assert_equal [ 1, "Boss 1", nil, 500, 10_000 ], [ boss.number, boss.name, boss.boss_image_id, boss.hp, boss.hp_per_hour_milli ]
    assert_equal "bosses/placeholder.webp", boss.art_path
  end

  test "editing the settings or the lists later never changes a boss that exists" do
    BossName.create!(name: "Original")
    boss = Bosses::Spawn.after(nil, at: NOW)
    BossSetting.current.update!(next_hp: 9_999, next_hp_per_hour_milli: 1_000)
    BossName.delete_all
    assert_equal [ "Original", 500, 10_000 ], [ boss.reload.name, boss.hp, boss.hp_per_hour_milli ]
  end

  test "after numbers the chain one past the highest" do
    make_boss(number: 7, defeated_at: NOW - 1.day)
    assert_equal 8, Bosses::Spawn.after(Boss.last, at: NOW).number
  end

  test "after never repeats the previous picture or name when there is a choice" do
    images = Array.new(3) { make_boss_image }
    %w[Alpha Beta Gamma].each { |name| BossName.create!(name: name) }
    previous = make_boss(name: "Alpha", boss_image: images.first, defeated_at: NOW - 1.day)
    chain = [ previous ]
    10.times do |index|
      chain.last.update_columns(defeated_at: NOW + index.minutes, ended_at: NOW + index.minutes)
      successor = Bosses::Spawn.after(chain.last, at: NOW + index.minutes)
      assert_not_equal chain.last.name, successor.name
      assert_not_equal chain.last.boss_image_id, successor.boss_image_id
      chain << successor
    end
  end

  test "after with empty pools still creates the boss, so a defeat never fails for lack of art or names" do
    assert_difference "Boss.count", 1 do
      assert_equal "Boss 1", Bosses::Spawn.after(nil, at: NOW).name
    end
  end

  test "after does not rescue: a second live boss is refused by the database" do
    make_boss
    assert_raises(ActiveRecord::RecordNotUnique) { Bosses::Spawn.after(nil, at: NOW) }
  end

  # ---- ensure_live ----

  test "ensure_live starts the chain on an empty table, once" do
    boss = Bosses::Spawn.ensure_live(now: NOW)
    assert_equal [ 1, NOW ], [ boss.number, boss.spawned_at ]
    assert_nil Bosses::Spawn.ensure_live(now: NOW + 1.minute)
    assert_equal 1, Boss.count
  end

  test "ensure_live spawns after a boss that ended without a successor, at the given instant" do
    ended = make_boss(spawned_at: Time.utc(2026, 11, 13), ended_at: NOW) # a legacy boss that ended undefeated
    boss = Bosses::Spawn.ensure_live(now: NOW)
    assert_equal ended.number + 1, boss.number
    assert_equal ended.reload.ended_at, boss.spawned_at, "the predecessor's end is the successor's start"
    assert_nil ended.defeated_at
    assert_nil Bosses::Spawn.ensure_live(now: NOW)
  end

  test "ensure_live heals a defeat nobody recorded: the live boss's damage already reaches its health" do
    boss = make_boss(hp: 10)
    ship_damage(@user, 10 * HOUR, multiplier_milli: 1000) # exactly 10 HP at x1

    successor = Bosses::Spawn.ensure_live(now: NOW)

    assert_equal [ boss.number + 1, true ], [ successor.number, boss.reload.defeated? ]
    assert_equal boss.ended_at, successor.spawned_at
    assert_equal boss.defeated_at, boss.ended_at
    assert_equal 0, Bosses::Damage.for(successor)
    assert_equal 1, Boss.live.count
  end

  test "ensure_live leaves a healthy chain alone, and a boss one HP-second short" do
    boss = make_boss(hp: 10)
    ship_damage(@user, (10 * HOUR) - 1, multiplier_milli: 1000)
    assert_nil Bosses::Spawn.ensure_live(now: NOW)
    assert_equal [ 1, false ], [ Boss.count, boss.reload.defeated? ]
  end

  test "ensure_live does not end a live boss from before the chain: only the cutover does" do
    boss = make_boss
    Boss.connection.execute("UPDATE bosses SET starts_on = '2026-11-13', ends_on = '2026-11-19' WHERE id = #{boss.id}") # the columns the model ignores
    assert_nil Bosses::Spawn.ensure_live(now: Time.utc(2026, 12, 20))
    assert_predicate boss.reload, :live?
  end

  test "ensure_live treats the database refusing a second live boss as already done" do
    stub_method(Bosses::Spawn, :after, ->(*, **) { raise ActiveRecord::RecordNotUnique, "bosses_one_live" }) do
      assert_nil Bosses::Spawn.ensure_live(now: NOW)
    end
  end

  test "ensure_live heals even when the last boss was defeated and its successor is missing" do
    fallen = make_boss(defeated_at: NOW)
    boss = Bosses::Spawn.ensure_live(now: NOW)
    assert_equal fallen.ended_at, boss.spawned_at
    assert_equal 1, Boss.live.count
  end
end
