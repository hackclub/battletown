require "test_helper"
require_relative "../../support/dev_simulator_test_support"

# "Defeat this boss": one simulated ship for the health that is left, through the same defeat, spawn and broadcast the game runs.
class DevSimulatorDefeatTest < ActiveSupport::TestCase
  include DevSimulatorTestSupport

  setup do
    local_database!
    @boss = make_current_boss(hp_seconds: 100 * HOUR)
    @next = make_boss(starts_on: friday_on_or_before(utc_today) + 7, name: "Up next", hp_seconds: 60 * HOUR)
  end

  teardown { restore_database_host! }

  test "refuses without a simulated player, and writes nothing" do
    assert_raises(DevSimulator::Refused) { DevSimulator::Defeat.call }
    assert_equal 0, Ship.count
    assert_nil @boss.reload.defeated_at
  end

  test "refuses when the live boss has already fallen, and when no boss is live" do
    DevSimulator::Players.call(count: 1, today: utc_today)
    result = DevSimulator::Defeat.call
    assert_equal [ @boss.name, "Up next" ], [ result.boss_name, result.spawned_name ]

    Boss.where(id: @next.id).update_all(defeated_at: Time.current) # it fell too: nobody queued, nothing standing
    assert_match(/already defeated.*Nobody is queued/, assert_raises(DevSimulator::Refused) { DevSimulator::Defeat.call }.message)

    Boss.delete_all
    assert_match(/no boss live right now/, assert_raises(DevSimulator::Refused) { DevSimulator::Defeat.call }.message)
  end

  test "ships exactly the remaining health, so the boss falls and the queued boss spawns at full health" do
    DevSimulator::Players.call(count: 3, today: utc_today)
    DevSimulator::Ship.call(mode: "count", count: 1, today: utc_today, hours_min: 2, hours_max: 2)
    left = 100 * HOUR - Bosses::Damage.for(@boss)

    result = DevSimulator::Defeat.call

    assert_equal left, result.seconds
    assert_predicate @boss.reload, :defeated?
    assert_equal 100 * HOUR, Bosses::Damage.for(@boss), "exactly its health: no overkill"
    assert_equal @boss.closed_at, @next.reload.spawned_at
    assert_equal 0, Bosses::Damage.for(@next)
    assert_equal "Up next", result.spawned_name
  end

  test "reports that nobody is queued when the queue is empty, and the defeat still happens" do
    @next.destroy!
    DevSimulator::Players.call(count: 1, today: utc_today)
    result = DevSimulator::Defeat.call
    assert_nil result.spawned_name
    assert_predicate @boss.reload, :defeated?
  end

  test "runs the live broadcast like a real ship does" do
    DevSimulator::Players.call(count: 1, today: utc_today)
    pubsub = ActionCable.server.pubsub
    pubsub.clear
    DevSimulator::Defeat.call
    assert_equal "Up next", JSON.parse(pubsub.broadcasts("boss_stage").last)["boss_name"]
  end

  test "status counts the queue and names the next boss" do
    status = DevSimulator::Status.call(user: users(:onboarded), today: utc_today)
    assert_equal [ 1, "Up next" ], status.values_at(:queued_bosses, :next_boss)
    DevSimulator::Players.call(count: 1, today: utc_today)
    DevSimulator::Defeat.call
    status = DevSimulator::Status.call(user: users(:onboarded), today: utc_today)
    assert_equal [ 0, nil, "Up next" ], [ status[:queued_bosses], status[:next_boss], status[:boss][:name] ]
  end

  test "reset with clear_defeat undoes the spawn, a chain of falls included, and never trips the windows constraint" do
    third = make_boss(starts_on: friday_on_or_before(utc_today) + 14, name: "Third", hp_seconds: 10 * HOUR)
    DevSimulator::Players.call(count: 1, today: utc_today)
    2.times { DevSimulator::Defeat.call }
    assert_not_nil third.reload.spawned_at
    Boss.where(id: [ @boss.id, @next.id ]).each { |boss| assert_predicate boss, :defeated? }

    result = DevSimulator::Reset.call(today: utc_today, clear_defeat: true)

    assert_operator result.cleared_defeat, :>=, 1
    [ @boss, @next, third ].each(&:reload)
    assert_equal [ nil, nil, nil ], [ @boss.defeated_at, @boss.closed_at, @boss.spawned_at ]
    assert_equal [ nil, nil, nil ], [ @next.defeated_at, @next.closed_at, @next.spawned_at ]
    assert_nil third.spawned_at
    assert_equal [ @next.id, third.id ], Boss.queued.pluck(:id)
    assert_equal @boss, Bosses::Current.at(Time.current)
  end
end
