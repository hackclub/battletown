require "test_helper"
require_relative "../../support/bosses_helper"

# The next boss spawns as soon as the old one is defeated (Bosses::Spawn, called by Bosses::CheckDefeat and, for a boss added later,
# by Bosses::Spawn.fill_vacancy). Everything runs under travel_to inside the first boss's week, because a boss is only ever spawned while
# the fallen boss's window is open.
class Bosses::SpawnTest < ActiveSupport::TestCase
  include BossesHelper

  TUESDAY = Time.utc(2026, 11, 17, 14, 30, 0)
  NEXT_FRIDAY = FRIDAY + 7

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
    @a = make_boss(hp_seconds: 3_600) # Fri 13 Nov to Thu 19 Nov
    @b = make_boss(starts_on: NEXT_FRIDAY, hp_seconds: 7_200, name: "Second")
  end

  # Ships that bring boss A down at TUESDAY, the way the game does: a ship, then the check for it.
  def kill_a(seconds: 3_600, at: TUESDAY)
    ship = ship_damage(@user, seconds, on: at)
    travel_to(at + 1.second) { Bosses::CheckDefeat.for_ship(ship) }
    ship
  end

  test "defeating a boss spawns the earliest queued boss at once, at full health" do
    c = make_boss(starts_on: NEXT_FRIDAY + 7, name: "Third")
    kill = kill_a
    @a.reload
    @b.reload

    assert_predicate @a, :defeated?
    assert_not_nil @a.closed_at
    assert_equal @a.closed_at, @b.spawned_at
    assert_operator @b.spawned_at, :>=, @a.defeated_at
    assert_operator @b.spawned_at, :>, kill.submitted_at, "the spawn is strictly after the killing ship"
    assert_nil c.reload.spawned_at, "only the earliest queued boss spawns"
    assert_equal [ FRIDAY, THURSDAY ], [ @a.starts_on, @a.ends_on ], "the fallen boss keeps its dates"
    assert_equal [ NEXT_FRIDAY, NEXT_FRIDAY + 6 ], [ @b.starts_on, @b.ends_on ], "an early boss keeps its dates"
    assert_equal 0, Bosses::Damage.for(@b)
    assert_equal :live, @b.phase(now: TUESDAY + 1.minute)
    assert_equal :defeated, @a.phase(now: TUESDAY + 1.minute)
  end

  test "the ship that killed a boss counts for that boss only, and nothing is carried over" do
    kill_a(seconds: 10_000) # far past the health
    assert_equal 10_000, Bosses::Damage.for(@a.reload)
    assert_equal 6_400, Bosses::BossMath.overkill(Bosses::Damage.for(@a), @a.hp_seconds)
    assert_equal 0, Bosses::Damage.for(@b.reload)
    assert_equal @b, Bosses::Current.at(TUESDAY + 1.minute)
    assert_equal [ @user.id ], Bosses::Damage.ships_in(@a).pluck(:user_id)
    assert_empty Bosses::Damage.ships_in(@b)
  end

  test "ships submitted before the spawn never hit the new boss, ships after it do" do
    early = ship_damage(@other, 500, on: TUESDAY - 1.hour)
    kill_a
    late = ship_damage(@other, 700, on: @b.reload.spawned_at + 5.minutes)
    @a.reload

    assert_includes Bosses::Damage.ships_in(@a).pluck(:id), early.id
    assert_not_includes Bosses::Damage.ships_in(@b).pluck(:id), early.id
    assert_equal [ late.id ], Bosses::Damage.ships_in(@b).pluck(:id)
    assert_not_includes Bosses::Damage.ships_in(@a).pluck(:id), late.id
    assert_equal 700, Bosses::Damage.for(@b)
  end

  test "a ship stamped exactly at the spawn instant belongs to the new boss" do
    kill_a
    spawn_at = @b.reload.spawned_at
    @a.reload
    edge = ship_damage(@other, 300, on: spawn_at)
    just_before = ship_damage(@other, 200, on: spawn_at - 0.000001)

    assert_equal [ edge.id ], Bosses::Damage.ships_in(@b).pluck(:id)
    assert_includes Bosses::Damage.ships_in(@a).pluck(:id), just_before.id
    assert_not_includes Bosses::Damage.ships_in(@a).pluck(:id), edge.id
  end

  test "under a frozen clock the killing ship still counts for the fallen boss" do
    ship = ship_damage(@user, 3_600, on: TUESDAY)
    travel_to(TUESDAY) { Bosses::CheckDefeat.for_ship(ship) } # now == ship.submitted_at

    assert_includes Bosses::Damage.ships_in(@a.reload).pluck(:id), ship.id
    assert_operator @b.reload.spawned_at, :>, ship.submitted_at
    assert_equal 3_600, Bosses::Damage.for(@a)
    assert_equal 1, Bosses::Damage.slain_count(@user, slayer_seconds: 3_600), "the killer keeps the Boss slayer badge"
  end

  test "the Boss slayer badge for the fallen boss needs a ship before the spawn, none after" do
    kill_a
    after = ship_damage(@other, 3_600, on: @b.reload.spawned_at + 1.hour)
    assert_equal 1, Bosses::Damage.slain_count(@user, slayer_seconds: 3_600)
    assert_equal 0, Bosses::Damage.slain_count(@other, slayer_seconds: 3_600), "a ship after the spawn hit the next boss"
    assert_equal [ after.id ], Bosses::Damage.ships_in(@b).pluck(:id)
  end

  test "no queued boss: the defeat is recorded and nothing spawns, and the fallen boss keeps taking hits" do
    @b.destroy!
    kill_a
    assert_predicate @a.reload, :defeated?
    assert_nil @a.closed_at
    assert_equal @a, Bosses::Current.at(TUESDAY + 1.hour)
    later = ship_damage(@other, 100, on: TUESDAY + 2.hours)
    assert_includes Bosses::Damage.ships_in(@a).pluck(:id), later.id, "unchanged behaviour: a ship after the kill still counts for it"
  end

  test "fill_vacancy spawns a boss added after the defeat, the moment it is added" do
    @b.destroy!
    kill_a
    ship_between = ship_damage(@other, 111, on: TUESDAY + 3.hours)
    added = make_boss(starts_on: NEXT_FRIDAY, name: "Added later", hp_seconds: 9_000)

    spawned = travel_to(TUESDAY + 5.hours) { Bosses::Spawn.fill_vacancy }

    assert_equal added.id, spawned.id
    assert_equal TUESDAY + 5.hours, added.reload.spawned_at
    assert_equal added.spawned_at, @a.reload.closed_at, "the fallen boss closes at the spawn instant, not at its defeat"
    assert_includes Bosses::Damage.ships_in(@a).pluck(:id), ship_between.id
    assert_equal 0, Bosses::Damage.for(added)
  end

  test "fill_vacancy records a defeat nothing recorded (the hits are in, the boss is still marked live) and spawns the queued boss" do
    ship_damage(@user, 5_000, on: TUESDAY - 1.hour) # no CheckDefeat ran for it: the boss stands in the database though it is dead on paper
    assert_nil @a.reload.defeated_at

    spawned = travel_to(TUESDAY) { Bosses::Spawn.fill_vacancy }

    assert_equal @b.id, spawned.id
    assert_predicate @a.reload, :defeated?
    assert_equal @b.reload.spawned_at, @a.closed_at
    assert_nil travel_to(TUESDAY + 1.minute) { Bosses::Spawn.fill_vacancy }, "and it is done once"
  end

  test "fill_vacancy records the missed defeat even when nobody is queued, so a boss added later spawns at once" do
    @b.destroy!
    ship_damage(@user, 5_000, on: TUESDAY - 1.hour)

    assert_nil travel_to(TUESDAY) { Bosses::Spawn.fill_vacancy }
    assert_predicate @a.reload, :defeated?, "the defeat is on record now"
    assert_nil @a.closed_at

    added = make_boss(starts_on: NEXT_FRIDAY, name: "Added later")
    assert_equal added.id, travel_to(TUESDAY + 1.hour) { Bosses::Spawn.fill_vacancy }&.id
  end

  test "fill_vacancy leaves a live boss that has not taken enough damage alone" do
    ship_damage(@user, 1_000, on: TUESDAY - 1.hour)
    assert_nil travel_to(TUESDAY) { Bosses::Spawn.fill_vacancy }
    assert_not_predicate @a.reload, :defeated?
  end

  test "a caller whose clock was read before the defeat was recorded never spawns the boss before the defeat" do
    @b.destroy!
    kill_a
    added = make_boss(starts_on: NEXT_FRIDAY, name: "Added later")
    early_clock = @a.reload.defeated_at - 2.seconds
    spawned = Bosses::Spawn.fill_vacancy(now: early_clock)
    assert_equal added.id, spawned.id
    assert_operator added.reload.spawned_at, :>=, @a.reload.defeated_at
    assert_equal added.spawned_at, @a.closed_at
  end

  test "fill_vacancy does nothing when a boss is live, when none is defeated, when it already has a successor, and twice spawns once" do
    travel_to(TUESDAY) do
      assert_nil Bosses::Spawn.fill_vacancy, "the live boss is not defeated"
    end
    kill_a
    travel_to(TUESDAY + 1.hour) do
      assert_nil Bosses::Spawn.fill_vacancy, "the successor is already live"
      assert_nil Bosses::Spawn.fill_vacancy
    end
    assert_equal 1, Boss.where.not(spawned_at: nil).count
  end

  test "fill_vacancy never spawns once the fallen boss's week is over, the schedule governs" do
    @b.destroy!
    kill_a
    added = make_boss(starts_on: NEXT_FRIDAY + 7, name: "Far away")
    assert_nil travel_to(Time.utc(2026, 11, 20, 1)) { Bosses::Spawn.fill_vacancy }
    assert_nil added.reload.spawned_at
  end

  test "a defeat recorded after the week ended spawns nothing" do
    ship = ship_damage(@user, 3_600, on: Time.utc(2026, 11, 18, 12))
    travel_to(Time.utc(2026, 11, 20, 3)) { Bosses::CheckDefeat.for_ship(ship) }
    assert_predicate @a.reload, :defeated?
    assert_nil @a.closed_at
    assert_nil @b.reload.spawned_at
  end

  test "a chain: each boss that falls spawns the next" do
    c = make_boss(starts_on: NEXT_FRIDAY + 7, name: "Third", hp_seconds: 1_800)
    kill_a
    kill_b = ship_damage(@user, 7_200, on: @b.reload.spawned_at + 1.hour)
    travel_to(@b.spawned_at + 2.hours) { Bosses::CheckDefeat.for_ship(kill_b) }

    assert_predicate @b.reload, :defeated?
    assert_equal @b.closed_at, c.reload.spawned_at
    assert_equal c, Bosses::Current.at(c.spawned_at + 1.minute)
    assert_equal 0, Bosses::Damage.for(c)
  end

  test "a spawn that fails never undoes or blocks the defeat" do
    ship = ship_damage(@user, 3_600, on: TUESDAY)
    original = Bosses::Spawn.method(:after)
    Bosses::Spawn.define_singleton_method(:after) { |*, **| raise ActiveRecord::StatementInvalid, "boom" }
    result = begin
      travel_to(TUESDAY + 1.second) { Bosses::CheckDefeat.new(@a).call }
    ensure
      Bosses::Spawn.define_singleton_method(:after, original)
    end

    assert result, "the defeat is still recorded"
    assert_predicate @a.reload, :defeated?
    assert_nil @a.closed_at
    assert_nil @b.reload.spawned_at
    assert_equal @b, travel_to(TUESDAY + 2.hours) { Bosses::Spawn.fill_vacancy }, "the hourly safety net heals it"
    assert ship
  end

  test "a spawn that closes the fallen boss and then fails on the successor is rolled back whole, and the defeat stays" do
    ship = ship_damage(@user, 3_600, on: TUESDAY)
    # A real database refusal after the first write: the fallen boss is closed, then starting the successor is refused. (DDL is
    # transactional in Postgres, so the constraint goes away with the test's transaction.)
    Boss.connection.execute("ALTER TABLE bosses ADD CONSTRAINT bosses_test_no_spawn CHECK (spawned_at IS NULL) NOT VALID")
    result = travel_to(TUESDAY + 1.second) { Bosses::CheckDefeat.new(@a).call }

    assert result, "the defeat is recorded"
    assert_predicate @a.reload, :defeated?
    assert_nil @a.closed_at, "the half-done close was rolled back with the failed spawn"
    assert_nil @b.reload.spawned_at

    Boss.connection.execute("ALTER TABLE bosses DROP CONSTRAINT bosses_test_no_spawn")
    assert_equal @b, travel_to(TUESDAY + 2.hours) { Bosses::Spawn.fill_vacancy }, "the hourly safety net finishes the job"
    assert_equal @a.reload.closed_at, @b.reload.spawned_at
    assert ship
  end

  test "the caller's boss record shows the defeat and the close without a reload" do
    ship_damage(@user, 3_600, on: TUESDAY)
    check = Bosses::CheckDefeat.new(@a)
    assert travel_to(TUESDAY + 1.second) { check.call }
    assert_equal @b.id, check.spawned.id
    assert_not_nil @a.closed_at
    assert_not_predicate @a, :changed?
  end

  test "the spawn bumps lock_version, so an admin form opened before it is stale" do
    form = Boss.without_art_content.find(@b.id)
    kill_a
    form.name = "Edited after"
    assert_raises(ActiveRecord::StaleObjectError) { form.save! }
  end

  test "an admin edit committed before the spawn is what spawns" do
    travel_to(Time.utc(2026, 11, 16)) { @b.update!(hp_hours: 3) }
    kill_a
    assert_equal 3 * 3_600, @b.reload.hp_seconds
    assert_predicate @b, :spawned_early?
  end

  test "a spawned boss's health is locked at once, though its scheduled Friday is days away; a queued boss's is not" do
    c = make_boss(starts_on: NEXT_FRIDAY + 7, name: "Third")
    kill_a
    travel_to(TUESDAY + 1.hour) do
      @b.reload.hp_hours = 4
      assert_not @b.valid?
      assert_includes @b.errors[:hp_seconds], "can't change once the boss has started"
      assert_predicate @b, :begun?
      c.reload.hp_hours = 4
      assert_predicate c, :valid?
      assert_not_predicate c, :begun?
    end
  end

  test "reverting a defeat (the dev simulator's reset) puts the successor back in the queue without tripping the windows constraint" do
    kill_a
    assert DevSimulator::Reset.new(today: TUESDAY.to_date, clear_defeat: true, now: TUESDAY + 1.hour).send(:clear_defeat).positive?
    assert_nil @a.reload.defeated_at
    assert_nil @a.closed_at
    assert_nil @b.reload.spawned_at
    assert_equal [ @b.id ], Boss.queued(TUESDAY + 1.hour).pluck(:id)
    assert_equal @a, Bosses::Current.at(TUESDAY + 1.hour)
  end
end
