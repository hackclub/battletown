require "test_helper"
require_relative "../../support/bosses_helper"

# `bosses:cutover`: hands over the boss from before the chain, backfills what old pods wrote mid-rollout and starts the chain. Idempotent.
# The legacy boss is written with raw SQL (its weekly columns are ignored by the model but are still in the table in this release).
class Bosses::CutoverTest < ActiveSupport::TestCase
  include BossesHelper

  NOW = Time.utc(2026, 12, 1, 12)

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
  end

  def connection = ActiveRecord::Base.connection

  # A boss of the weekly design: Friday 27 Nov to Thursday 3 Dec, 500 hours (500 HP at 1 HP an hour after the migration).
  def legacy_boss(number: 1, starts_on: Date.new(2026, 11, 27), **columns)
    row = { name: "Legacy #{number}", hp: 500, hp_per_hour_milli: 1000, number: number, spawned_at: starts_on.in_time_zone("UTC"), starts_on: starts_on,
            ends_on: starts_on + 6, hp_seconds: 500 * 3600, art_key: "placeholder", created_at: NOW, updated_at: NOW }.merge(columns)
    quoted = row.values.map { |value| connection.quote(value) }.join(", ")
    id = connection.execute("INSERT INTO bosses (#{row.keys.join(', ')}) VALUES (#{quoted}) RETURNING id").getvalue(0, 0).to_i
    Boss.find(id)
  end

  # What an old pod writes mid-rollout: a submitted ship with no boss.
  def orphan_ship(seconds, at)
    ship = ship_damage(@user, seconds, on: at, boss: nil)
    assert_nil ship.boss_id
    ship
  end

  def claim_without_week(user, boss)
    connection.execute("INSERT INTO merch_claims (user_id, boss_id, item_key, item_name, status, claimed_at, created_at, updated_at) " \
                       "VALUES (#{user.id}, #{boss.id}, 'sticker', 'Sticker', 'requested', now(), now(), now()) RETURNING id").getvalue(0, 0).to_i
  end

  test "it hands over the legacy live boss undefeated, seeds the settings and names and spawns boss 1 from the config" do
    legacy = legacy_boss

    result = Bosses::Cutover.call(now: NOW)

    legacy.reload
    assert_equal [ NOW, nil ], [ legacy.ended_at, legacy.defeated_at ], "ended, and not a defeat: 'Ended before the chain'"
    assert_equal :ended, legacy.phase
    assert_equal legacy.id, result.handed_over

    boss = result.boss
    assert_equal [ 2, 500, 10_000, NOW ], [ boss.number, boss.hp, boss.hp_per_hour_milli, boss.spawned_at ]
    assert_equal legacy.ended_at, boss.spawned_at
    assert_equal [ boss ], Boss.live.to_a
    assert_operator BossName.count, :>, 0
    assert_not_nil BossSetting.current.names_seeded_at
    assert_equal 0, Bosses::Damage.for(boss), "it starts at full health"
  end

  test "it backfills ships old pods submitted mid-rollout onto the boss whose window held them, and counts them" do
    legacy = legacy_boss
    inside = orphan_ship(2 * HOUR, Time.utc(2026, 11, 30, 12))
    before = orphan_ship(HOUR, Time.utc(2026, 11, 20, 12)) # in no window
    draft = ship_damage(@other, HOUR, status: "draft")

    result = Bosses::Cutover.call(now: NOW)

    assert_equal 1, result.ships_backfilled
    assert_equal legacy.id, inside.reload.boss_id
    assert_nil before.reload.boss_id
    assert_nil draft.reload.boss_id
    assert_equal 1000, inside.damage_multiplier_milli
    assert_equal 2 * HOUR, Bosses::Damage.for(legacy), "legacy damage in HP stays its old hours"
  end

  test "it gives a merch claim written by an old pod its week" do
    legacy = legacy_boss
    id = claim_without_week(@user, legacy)
    result = Bosses::Cutover.call(now: NOW)
    assert_equal 1, result.claims_backfilled
    assert_equal Date.new(2026, 11, 27), MerchClaim.find(id).week_starts_on
  end

  test "it is idempotent: a second run changes nothing and reports nothing done" do
    legacy = legacy_boss
    orphan_ship(HOUR, Time.utc(2026, 11, 30, 12))
    claim_without_week(@user, legacy)
    first = Bosses::Cutover.call(now: NOW)

    assert_no_difference [ "Boss.count", "BossName.count" ] do
      second = Bosses::Cutover.call(now: NOW + 1.hour)
      assert_equal [ 0, 0, nil ], [ second.ships_backfilled, second.claims_backfilled, second.handed_over ]
      assert_equal first.boss, second.boss
    end
    assert_equal NOW, legacy.reload.ended_at
    assert_equal 1, Boss.live.count
  end

  test "on a database that is already on the chain it only makes sure a boss is live" do
    boss = make_boss
    result = Bosses::Cutover.call(now: NOW)
    assert_nil result.handed_over
    assert_equal boss, result.boss
    assert_equal 1, Boss.count
  end

  test "on an empty database it starts the chain" do
    result = Bosses::Cutover.call(now: NOW)
    assert_nil result.handed_over
    assert_equal 1, result.boss.number
  end

  test "a legacy boss that went live early for the earliest time zone (its start is still ahead of now) ends at its start, and the successor begins then" do
    starts_on = Date.new(2026, 12, 4) # a Friday: Thursday afternoon UTC is already Friday in UTC+14
    legacy = legacy_boss(starts_on: starts_on)
    now = Time.utc(2026, 12, 3, 14)

    result = Bosses::Cutover.call(now: now)

    assert_equal legacy.id, result.handed_over
    assert_equal starts_on.in_time_zone("UTC"), legacy.reload.ended_at, "the database refuses an end before the start, so it ends no earlier than it began"
    assert_nil legacy.defeated_at
    assert_equal legacy.ended_at, result.boss.spawned_at, "the successor starts at the instant its predecessor ended, as after every defeat"
    assert_equal [ result.boss ], Boss.live.to_a
  end

  test "a legacy boss that already fell is not touched" do
    fallen = legacy_boss(defeated_at: Time.utc(2026, 11, 28), ended_at: Time.utc(2026, 11, 28))
    result = Bosses::Cutover.call(now: NOW)
    assert_nil result.handed_over
    assert_equal [ Time.utc(2026, 11, 28), Time.utc(2026, 11, 28) ], [ fallen.reload.defeated_at, fallen.ended_at ]
    assert_equal fallen.number + 1, result.boss.number
  end

  test "nobody earns a slayer badge for the boss that was handed over" do
    legacy = legacy_boss
    ship_damage(@user, Bosses::Config.current.slayer_seconds, boss: legacy)
    Bosses::Cutover.call(now: NOW)
    assert_equal 0, Bosses::Damage.slain_count(@user)
  end

  test "it is all one transaction: a failure while spawning leaves the legacy boss live" do
    legacy = legacy_boss
    stub_method(Bosses::Spawn, :ensure_live, ->(**) { raise "boom" }) do
      assert_raises(RuntimeError) { Bosses::Cutover.call(now: NOW) }
    end
    assert_nil legacy.reload.ended_at
    assert_equal 1, Boss.count
  end
end
