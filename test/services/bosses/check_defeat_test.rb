require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/ships_test_support"

# CheckDefeat records a defeat and its successor together; Assign stamps a ship with its boss and settles the kill under the chain lock.
class Bosses::CheckDefeatTest < ActiveSupport::TestCase
  include BossesHelper
  include ShipsTestSupport

  AT = Time.utc(2026, 11, 16, 12)

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
    @boss = make_boss(hp: 1, hp_per_hour_milli: 1000) # 1 HP at x1: one shipped hour
  end

  # A real submission at a fixed time: coded time on the ledger, then Ships::Submit (which attaches and settles).
  def submit_real_ship(user, seconds, at: AT, project: nil)
    project ||= make_project(user, name: "Real #{SecureRandom.hex(3)}", hackatime: "real-#{SecureRandom.hex(3)}")
    hackatime = project.hackatime_links.first.hackatime_project
    code(user, at.to_date, seconds, hackatime: hackatime)
    travel_to(at) { Ships::Submit.call(project: project, attributes: ship_attrs, submit: true, now: at) }
  end

  # ---- CheckDefeat ----

  test "one HP-second short is not defeated, exact health is" do
    ship_damage(@user, HOUR - 1)
    assert_not Bosses::CheckDefeat.call(@boss)
    assert_nil @boss.reload.defeated_at
    assert_equal 1, Boss.count

    ship_damage(@other, 1)
    assert Bosses::CheckDefeat.call(@boss)
    assert_predicate @boss.reload, :defeated?
  end

  test "the defeat and the successor are one step: same instant, one new live boss at full health" do
    ship_damage(@user, 2 * HOUR)
    check = Bosses::CheckDefeat.new(@boss)
    assert check.call(at: AT)

    @boss.reload
    assert_equal [ AT, AT ], [ @boss.defeated_at, @boss.ended_at ]
    successor = check.spawned
    assert_equal [ 2, AT ], [ successor.number, successor.spawned_at ]
    assert_equal [ successor ], Boss.live.to_a
    assert_equal 0, Bosses::Damage.for(successor), "the overkill is not carried over"
    assert_equal 2 * HOUR, Bosses::Damage.for(@boss), "the overkill stays on the boss that fell"
  end

  test "the caller's boss shows the defeat without a reload" do
    ship_damage(@user, HOUR)
    Bosses::CheckDefeat.call(@boss)
    assert_predicate @boss, :defeated?
    assert_not_nil @boss.ended_at
    assert_not_predicate @boss, :changed?
  end

  test "call returns true only the first time, and the instant never moves" do
    ship_damage(@user, 2 * HOUR)
    assert Bosses::CheckDefeat.call(@boss, at: AT)
    assert_not Bosses::CheckDefeat.call(@boss, at: AT + 1.hour)
    assert_equal AT, @boss.reload.defeated_at
    assert_equal 2, Boss.count, "one defeat, one successor"
  end

  test "the instant is never before the boss spawned" do
    ship_damage(@user, HOUR)
    Bosses::CheckDefeat.call(@boss, at: @boss.spawned_at - 1.day)
    assert_equal @boss.spawned_at, @boss.reload.ended_at
  end

  test "coding alone never defeats the boss, however much" do
    add_hours(@user, EVENT_START, 20 * HOUR)
    add_hours(@other, EVENT_START + 1, 20 * HOUR)
    assert_not Bosses::CheckDefeat.call(@boss)
    assert_nil @boss.reload.defeated_at
  end

  test "ships from different people all feed the same boss" do
    big = Boss.find(@boss.id)
    big.update_columns(hp: 2)
    ship_damage(@user, HOUR)
    assert_not Bosses::CheckDefeat.call(big)
    ship_damage(@other, HOUR)
    assert Bosses::CheckDefeat.call(big)
  end

  test "a withdrawn, rejected or draft ship is not damage" do
    ship_damage(@user, 5 * HOUR, status: "withdrawn")
    ship_damage(@user, 5 * HOUR, status: "rejected")
    ship_damage(@user, 5 * HOUR, status: "draft")
    assert_not Bosses::CheckDefeat.call(@boss)
  end

  test "a defeat is never undone when a withdrawn ship lowers the damage" do
    ship = ship_damage(@user, 5 * HOUR)
    assert Bosses::CheckDefeat.call(@boss, at: AT)

    ship.update!(status: "withdrawn")
    assert_equal 0, Bosses::Damage.for(@boss)
    assert_not Bosses::CheckDefeat.call(@boss)
    assert_equal AT, @boss.reload.defeated_at
    assert_equal 2, Boss.count, "and the successor stays"
  end

  test "it does not touch a boss that is not live any more" do
    ship_damage(@user, 2 * HOUR)
    Bosses::CheckDefeat.call(@boss, at: AT)
    stale = Boss.find(@boss.id)
    assert_not Bosses::CheckDefeat.call(stale)
    assert_equal 2, Boss.count
  end

  test "a failure anywhere, the spawn included, takes the half-written defeat with it" do
    ship_damage(@user, 2 * HOUR)
    stub_method(Bosses::Spawn, :after, ->(*, **) { raise "boom" }) do
      assert_raises(RuntimeError) { Bosses::CheckDefeat.call(@boss, at: AT) }
    end
    @boss.reload
    assert_nil @boss.defeated_at
    assert_nil @boss.ended_at
    assert_equal 1, Boss.count
  end

  # ---- Assign.attach ----

  test "attach puts a submitted ship on the live boss with the multiplier it gets" do
    ship = Ship.new(user: @user, submitted_at: AT)
    boss = Bosses::Assign.attach(ship)
    assert_equal [ @boss, @boss.id, 1000 ], [ boss, ship.boss_id, ship.damage_multiplier_milli ]
  end

  test "attach stamps the boss's own base times last week's bonus" do
    @boss.update_columns(hp: 500, hp_per_hour_milli: 10_000)
    ship_damage(@other, 100 * HOUR, on: Time.utc(2026, 11, 17, 12), multiplier_milli: 1000)
    ship = Ship.new(user: @user, submitted_at: Time.utc(2026, 11, 24, 12))
    travel_to(Time.utc(2026, 11, 24, 12)) { Bosses::Assign.attach(ship) }
    assert_equal 12_000, ship.damage_multiplier_milli # 100 h last week is +20%
  end

  test "attach starts the chain when there is no boss, so a ship is never without one" do
    Boss.delete_all
    ship = Ship.new(user: @user, submitted_at: AT)
    boss = nil
    assert_difference "Boss.count", 1 do
      boss = Bosses::Assign.attach(ship)
    end
    assert_equal [ boss.id, 1 ], [ ship.boss_id, boss.number ]
  end

  # ---- Assign.settle ----

  test "settle defeats the boss for the ship that crosses its health and creates the successor" do
    ship = ship_damage(@user, HOUR)
    outcome = Bosses::Assign.settle(ship, now: AT)
    assert_predicate outcome, :defeated?
    assert_not_predicate outcome, :failed?
    assert_equal [ @boss.id, 2 ], [ outcome.boss.id, outcome.successor.number ]
    assert_equal AT, @boss.reload.ended_at
  end

  test "settle leaves a boss that is still standing" do
    boss = Boss.find(@boss.id)
    boss.update_columns(hp: 3)
    outcome = Bosses::Assign.settle(ship_damage(@user, HOUR), now: AT)
    assert_not_predicate outcome, :defeated?
    assert_nil outcome.successor
    assert_equal 1, Boss.count
  end

  test "a failed defeat is logged by class name, leaves the ship attached and the boss undefeated, and the safety net heals it once" do
    ship = ship_damage(@user, 2 * HOUR)
    logged = []
    outcome = nil
    stub_method(Bosses::Spawn, :after, ->(*, **) { raise "secret detail" }) do
      stub_method(Rails.logger, :error, ->(message) { logged << message }) do
        outcome = Bosses::Assign.settle(ship, now: AT)
      end
    end

    assert_predicate outcome, :failed?
    assert_not_predicate outcome, :defeated?
    assert_equal @boss.id, ship.reload.boss_id
    assert_equal [ nil, nil, 1 ], [ @boss.reload.defeated_at, @boss.ended_at, Boss.count ]
    assert_equal [ "bosses.defeat failed error=RuntimeError" ], logged, "the class name only, never the message"

    healed = Bosses::Spawn.ensure_live(now: AT)
    assert_equal [ 2, true ], [ healed.number, @boss.reload.defeated? ]
    assert_nil Bosses::Spawn.ensure_live(now: AT)
    assert_equal 2, Boss.count
  end

  # ---- real submits ----

  test "submitting a ship big enough to cover the health defeats the boss in the same transaction, once" do
    ship = submit_real_ship(@user, HOUR)
    assert_predicate @boss.reload, :defeated?
    assert_equal @boss.id, ship.boss_id
    first = @boss.defeated_at

    other = submit_real_ship(@other, 2 * HOUR, at: AT + 1.day)
    assert_equal first, @boss.reload.defeated_at, "later ships do not move it"
    assert_equal Boss.live.first.id, other.boss_id, "the next ship lands on the successor"
    assert_equal [ 2 * HOUR, 20 ], [ Bosses::Damage.raw_seconds(Boss.live.first), Bosses::BossMath.to_hp(Bosses::Damage.for(Boss.live.first)) ],
                 "the successor's first rate is 10 HP an hour from the settings: 2 hours are 20 HP"
  end

  test "a ship that is too small leaves the boss standing" do
    big = Boss.find(@boss.id)
    big.update_columns(hp: 10)
    submit_real_ship(@user, 2 * HOUR)
    assert_equal 2 * HOUR, Bosses::Damage.for(big)
    assert_nil big.reload.defeated_at
  end

  test "a rejected ship gives its hours back and the same hours shipped again are a NEW ship on the then-live boss, counted once" do
    big = Boss.find(@boss.id)
    big.update_columns(hp: 3)
    project = make_project(@user)
    code(@user, AT.to_date, 2 * HOUR)
    first = travel_to(AT) { Ships::Submit.call(project: project, attributes: ship_attrs, submit: true, now: AT) }
    assert_equal 2 * HOUR, Bosses::Damage.for(big)
    Ships::RequestChanges.call(ship: first, reviewer: @other, todos: [ "Add a demo link" ])
    assert_equal 0, Bosses::Damage.for(big), "a rejected ship gives its hours back"

    # Meanwhile somebody else's ship brings the boss down.
    submit_real_ship(@other, 3 * HOUR, at: AT + 1.hour)
    successor = Boss.live.first
    assert_not_equal big.id, successor.id

    again = travel_to(AT + 2.hours) { Ships::Submit.call(project: project, attributes: ship_attrs, submit: true, now: AT + 2.hours) }
    assert_not_equal first.id, again.id
    assert_equal successor.id, again.boss_id, "stamped with the boss live at ITS submit"
    assert_equal big.id, first.reload.boss_id, "the rejected ship keeps its boss for history"
    assert_equal 2 * HOUR, Bosses::Damage.raw_seconds(successor)
    assert_equal 3 * HOUR, Bosses::Damage.raw_seconds(big), "only the ship that really counted is on the old boss"
  end

  test "approving at fewer hours lowers the damage and never un-defeats the boss" do
    big = Boss.find(@boss.id)
    big.update_columns(hp: 2)
    ship = submit_real_ship(@user, 2 * HOUR)
    assert_predicate big.reload, :defeated?

    Ships::Approve.call(ship: ship, reviewer: @other, approved_seconds: HOUR, reduction_reason: "Fewer hours", now: AT)
    assert_equal HOUR, Bosses::Damage.for(big), "the approved hours are the damage now"
    assert_predicate big.reload, :defeated?
    assert_equal 2, Boss.count, "and no successor is removed"
  end

  test "an old ship with no boss can still be approved" do
    legacy = ship_damage(@user, HOUR, boss: nil)
    assert_nothing_raised { Ships::Approve.call(ship: legacy, reviewer: @other, approved_seconds: HOUR, reduction_reason: "Fewer hours", now: AT) }
    assert_nil legacy.reload.boss_id
  end
end
