require "test_helper"
require_relative "../../support/dev_simulator_test_support"

# "Defeat this boss": one simulated ship for the health that is left, through the same chain, defeat, spawn and broadcast the game runs.
class DevSimulatorDefeatTest < ActiveSupport::TestCase
  include DevSimulatorTestSupport

  setup do
    local_database!
    @boss = make_current_boss(hp: 100) # 100 HP at 10 HP an hour: 10 hours
  end

  teardown { restore_database_host! }

  def players!(count) = DevSimulator::Players.call(count: count, today: utc_today)

  # A frozen last-week figure, so the multiplier has a bonus (50 h a step, +10% a step): 200 hours is +40%.
  def freeze_last_week!(hours)
    week = Game::Weeks.for(Time.current.utc.to_date).previous
    WeekActivity.where(week_starts_on: week.starts_on).delete_all # something that already asked for the figure froze a real one
    WeekActivity.create!(week_starts_on: week.starts_on, shipped_seconds: hours * HOUR)
  end

  test "refuses without a simulated player, and writes nothing" do
    assert_raises(DevSimulator::Refused) { DevSimulator::Defeat.call }
    assert_equal 0, Ship.count
    assert_nil @boss.reload.defeated_at
  end

  test "refuses when no boss is live, and writes nothing" do
    players!(1)
    Boss.delete_all

    assert_match(/no boss yet/, assert_raises(DevSimulator::Refused) { DevSimulator::Defeat.call }.message)
    assert_equal 0, Ship.count
    assert_equal 0, Boss.count
  end

  test "ships exactly the health that is left: the boss falls, no overkill beyond a second, and its successor is live at full health" do
    players!(3)
    DevSimulator::Ship.call(mode: "count", count: 1, today: utc_today, hours_min: 2, hours_max: 2)
    left = 100 * HOUR - Bosses::Damage.for(@boss)
    assert_equal 100 * HOUR - (2 * HOUR * 10), left

    result = DevSimulator::Defeat.call

    assert_equal left / 10, result.seconds, "left at 10 HP an hour"
    assert_equal left, result.damage
    assert_predicate @boss.reload, :defeated?
    assert_equal 100 * HOUR, Bosses::Damage.for(@boss), "exactly its health"
    successor = Bosses::Current.live
    assert_not_equal @boss.id, successor.id
    assert_equal @boss.ended_at, successor.spawned_at, "the chain hands over in one instant"
    assert_equal 0, Bosses::Damage.for(successor)
    assert_equal successor.name, result.spawned_name
    assert_equal @boss.name, result.boss_name
    assert_equal 1, Boss.live.count
  end

  test "the ship goes through the chain like a real one: attached to the boss, stamped with the multiplier, submitted" do
    players!(1)

    DevSimulator::Defeat.call

    ship = Ship.find_by!(user: DevSimulator.players.first)
    assert_predicate ship, :status_submitted?
    assert_equal @boss.id, ship.boss_id
    assert_equal 10_000, ship.damage_multiplier_milli
    assert_equal [ ship.coded_seconds ], ship.daily_seconds.values
  end

  test "rounds the hours UP so a multiplier that does not divide the health still kills it" do
    players!(1)
    @boss.update_columns(hp_per_hour_milli: 3_333) # 100 HP at 3.333 HP an hour

    result = DevSimulator::Defeat.call

    assert_equal (100 * HOUR * 1000).ceildiv(3_333), result.seconds
    assert_predicate @boss.reload, :defeated?
    assert_operator Bosses::Damage.for(@boss), :>=, 100 * HOUR
    assert_operator Bosses::Damage.for(@boss) - (100 * HOUR), :<, 4, "a few HP-seconds over at most"
  end

  test "knows last week's bonus: a +40% multiplier is on the ship, and the hours are worked out from it" do
    players!(1)
    freeze_last_week!(200)

    result = DevSimulator::Defeat.call

    assert_equal 14_000, Ship.find_by!(user: DevSimulator.players.first).damage_multiplier_milli
    assert_equal (100 * HOUR * 1000).ceildiv(14_000), result.seconds
    assert_predicate @boss.reload, :defeated?
  end

  test "never ships less than a minute, and finishes a boss that already sits at full damage unrecorded" do
    players!(2)
    Boss.live.update_all(hp: 1, hp_per_hour_milli: 1_000_000) # 1 HP at 1000 HP an hour: 3.6 seconds
    assert_equal 60, DevSimulator::Defeat.call.seconds

    boss = Bosses::Current.live
    boss.update_columns(hp: 1)
    ship_damage(DevSimulator.players.second, 2 * HOUR, boss: boss) # 20 HP of damage on a 1 HP boss, and nothing recorded it
    assert_nil boss.reload.defeated_at

    assert_equal 60, DevSimulator::Defeat.call.seconds
    assert_predicate boss.reload, :defeated?
  end

  test "a chain of defeats: each one a new boss, always exactly one live" do
    players!(1)

    3.times { DevSimulator::Defeat.call }

    assert_equal 4, Boss.count
    assert_equal 3, Boss.where.not(defeated_at: nil).count
    assert_equal 1, Boss.live.count
    assert_equal [ 1, 2, 3, 4 ], Boss.order(:number).pluck(:number)
  end

  test "runs the live broadcast like a real ship does: one message, about the successor" do
    players!(1)
    pubsub = ActionCable.server.pubsub
    pubsub.clear

    result = DevSimulator::Defeat.call

    payload = JSON.parse(pubsub.broadcasts("boss_stage").last)
    assert_equal result.spawned_name, payload["boss_name"]
    assert_equal Bosses::Current.live.id, payload["boss_id"]
  end

  test "when the defeat cannot be recorded nothing is changed: no ship, no project, the boss still standing" do
    players!(1)
    projects = Project.count

    stub_method(Bosses::Spawn, :after, ->(*, **) { raise "no room for another boss" }) do
      assert_match(/could not be recorded/, assert_raises(DevSimulator::Refused) { DevSimulator::Defeat.call }.message)
    end

    assert_equal 0, Ship.count
    assert_equal projects, Project.count
    assert_nil @boss.reload.defeated_at
    assert_equal [ @boss.id ], Boss.live.pluck(:id)
  end

  test "a boss too big for one ship (the biggest health at the slowest rate) is refused plainly, changing nothing" do
    players!(1)
    @boss.update_columns(hp: 100_000, hp_per_hour_milli: 100) # a million hours: more seconds than a ship's column can hold
    projects = Project.count

    error = assert_raises(DevSimulator::Refused) { DevSimulator::Defeat.call }

    assert_match(/too many hours for one ship/, error.message)
    assert_equal 0, Ship.count
    assert_equal projects, Project.count
    assert_nil @boss.reload.defeated_at
  end

  test "refuses when the database is not on this machine" do
    players!(1)
    DevSimulator.define_singleton_method(:effective_host) { "db.example.com" }

    assert_raises(DevSimulator::Refused) { DevSimulator::Defeat.call }
    assert_equal 0, Ship.count
  end
end
