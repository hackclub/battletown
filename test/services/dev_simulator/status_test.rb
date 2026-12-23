require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/dev_simulator_test_support"

class DevSimulatorStatusTest < ActiveSupport::TestCase
  include DevSimulatorTestSupport

  setup do
    local_database!
    @boss = make_current_boss(hp: 1000) # 1000 HP at 10 HP an hour: 100 hours
    @user = users(:onboarded)
  end

  teardown { restore_database_host! }

  def status(**args) = DevSimulator::Status.call(user: @user, **args)

  test "reads the boss in HP from the same numbers as the dashboard, and the headcounts" do
    DevSimulator::Players.call(count: 4, today: utc_today)
    DevSimulator::Ship.call(mode: "all", today: utc_today, hours_min: 2, hours_max: 2)

    result = status

    boss = result[:boss]
    presenter = Bosses::Presenter.new(user: @user)
    assert_equal @boss.name, boss[:name]
    assert_equal "in_progress", boss[:state]
    assert_equal [ 1000, 920 ], boss.values_at(:hp, :hp_left), "4 ships of 2 hours at 10 HP an hour: 80 HP"
    assert_equal 80, boss[:damage_hp]
    assert_equal "10 HP an hour", boss[:multiplier]
    assert_equal [ presenter.health_percent, presenter.health_text ], boss.values_at(:health_percent, :health_text)
    assert_equal 92, boss[:health_percent]
    assert_equal 4, result[:players]
    assert_equal 4, result[:people_coded]
    assert_equal 4, result[:people_shipped]
    assert_operator result[:simulated_minutes_24h], :>=, 4 * 15
    assert_not_includes boss.keys, :arena_text, "the stage's own controller keeps the arena sentence"
    assert_equal 4, result[:simulated_ships_on_boss]
  end

  test "has no queue: there is no queued boss or next boss to report" do
    assert_not_includes status.keys, :queued_bosses
    assert_not_includes status.keys, :next_boss
    assert_not_includes status[:boss].keys, :next_boss_text
  end

  test "shows the multiplier in force now, bonus included, as HP an hour" do
    week = Game::Weeks.for(Time.current.utc.to_date).previous
    WeekActivity.where(week_starts_on: week.starts_on).delete_all
    WeekActivity.create!(week_starts_on: week.starts_on, shipped_seconds: 200 * HOUR) # +40% on 10 HP an hour

    assert_equal "14 HP an hour", status.dig(:boss, :multiplier)
  end

  test "after a defeat the numbers are the successor's, at full health" do
    DevSimulator::Players.call(count: 1, today: utc_today)
    DevSimulator::Defeat.call

    boss = status[:boss]

    assert_equal "Boss", boss[:name], "the live boss is the successor (the name list is empty in tests, so it is called just Boss)"
    assert_equal [ 100, "#{boss[:hp]}/#{boss[:hp]}" ], boss.values_at(:health_percent, :health_text)
    assert_equal [ boss[:hp], 0 ], boss.values_at(:hp_left, :damage_hp)
    assert_equal 0, status[:simulated_ships_on_boss], "the defeat ship is on the boss that fell"
  end

  test "counts only the last 24 hours: people and shippers" do
    DevSimulator::Players.call(count: 3, today: utc_today)
    DevSimulator::Ship.call(mode: "count", count: 1, today: utc_today, hours_min: 2, hours_max: 2)
    HourEntry.where(user: DevSimulator.players).update_all(recorded_at: 25.hours.ago)

    result = status
    assert_equal [ 0, 0 ], [ result[:people_coded], result[:people_shipped] ]
    assert_equal 0, result[:simulated_minutes_24h]
  end

  test "carries the last action's counts and nothing that names a person" do
    DevSimulator::Players.call(count: 2, today: utc_today)

    result = status(last: { shipped: 1 })
    assert_equal({ shipped: 1 }, result[:last])

    text = result.to_json
    assert_not_includes text, "Sim "
    assert_not_includes text, "sim!"
    assert_not_includes text, @user.display_name
  end

  test "with no boss yet there is no boss block, and the counts still work" do
    Boss.delete_all

    result = status

    assert_nil result[:boss]
    assert_equal 0, result[:players]
    assert_equal 0, result[:simulated_ships_on_boss]
  end

  test "refuses when the database is not on this machine" do
    DevSimulator.define_singleton_method(:effective_host) { "db.example.com" }

    assert_raises(DevSimulator::Refused) { status }
  end
end
