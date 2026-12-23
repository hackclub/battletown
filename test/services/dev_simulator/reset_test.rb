require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/every_table_rows"
require_relative "../../support/dev_simulator_test_support"

class DevSimulatorResetTest < ActiveSupport::TestCase
  include DevSimulatorTestSupport
  include EveryTableRows

  setup do
    local_database!
    @boss = make_current_boss
  end

  teardown { restore_database_host! }

  test "removes only the simulated players and everything that references them" do
    DevSimulator::Players.call(count: 3, today: utc_today)
    DevSimulator::Ship.call(mode: "all", today: utc_today)
    sim_ids = DevSimulator.players.pluck(:id)
    assert_operator ::Ship.where(user_id: sim_ids).count, :>, 0

    result = DevSimulator::Reset.call

    assert_equal 3, result.removed
    assert_equal 0, DevSimulator.players.count
    [ ::Ship, HourEntry, Project, HackatimeLink ].each { |model| assert_equal 0, model.where(user_id: sim_ids).count, model.name }
    assert_equal 0, Bosses::Damage.for(@boss)
  end

  test "a real user's rows are untouched, however many tables they fill" do
    real = user_with_rows_in_every_table
    counts = ActiveRecord::Base.connection.tables.index_with { |table| ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM #{ActiveRecord::Base.connection.quote_table_name(table)}") }
    real_counts = counts.slice("ships", "hour_entries", "projects", "orders", "coin_transactions")

    DevSimulator::Players.call(count: 3, today: utc_today)
    DevSimulator::Ship.call(mode: "all", today: utc_today)
    DevSimulator::Reset.call

    assert User.exists?(real.id)
    after = ActiveRecord::Base.connection.tables.index_with { |table| ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM #{ActiveRecord::Base.connection.quote_table_name(table)}") }
    assert_equal counts.except("schema_migrations", "ar_internal_metadata"), after.except("schema_migrations", "ar_internal_metadata")
    assert_equal real_counts, after.slice(*real_counts.keys)
  end

  test "a user whose id only looks similar is not removed" do
    lookalikes = %w[sim ident!sim!1 Sim!1 xsim!1].map { |uid| User.create!(hca_uid: uid, display_name: "Real #{uid}") }
    DevSimulator::Players.call(count: 1, today: utc_today)

    DevSimulator::Reset.call

    assert_equal lookalikes.size, User.where(id: lookalikes.map(&:id)).count
  end

  test "a defeat stays down after a reset unless asked to be undone" do
    DevSimulator::Players.call(count: 1, today: utc_today)
    DevSimulator::Defeat.call
    successor = Bosses::Current.live

    result = DevSimulator::Reset.call

    assert_equal [ 1, 0, nil ], [ result.removed, result.cleared_defeat, result.undo_refused ]
    assert_not_nil @boss.reload.defeated_at
    assert_equal successor, Bosses::Current.live
  end

  test "clear_defeat undoes the latest defeat: the successor goes, the fallen boss is the one live boss again, and its damage went with the players" do
    DevSimulator::Players.call(count: 2, today: utc_today)
    DevSimulator::Ship.call(mode: "all", today: utc_today, hours_min: 2, hours_max: 2)
    DevSimulator::Defeat.call
    assert_equal 2, Boss.count

    result = DevSimulator::Reset.call(clear_defeat: true)

    assert_equal [ 2, 1, nil ], [ result.removed, result.cleared_defeat, result.undo_refused ]
    assert_equal [ @boss.id ], Boss.pluck(:id), "the successor was never played, so it is deleted"
    assert_equal [ nil, nil ], [ @boss.reload.defeated_at, @boss.ended_at ]
    assert_equal @boss, Bosses::Current.live
    assert_equal 0, Bosses::Damage.for(@boss), "the simulated ships left with the players"
    assert_nothing_raised { DevSimulator::Players.call(count: 1, today: utc_today); DevSimulator::Defeat.call } # and it can be beaten again
  end

  test "each undo brings back one boss: a chain of defeats is undone one at a time, newest first" do
    DevSimulator::Players.call(count: 1, today: utc_today)
    2.times { DevSimulator::Defeat.call }
    first, second, third = Boss.order(:number).to_a
    assert_equal [ first, second ].map(&:defeated?), [ true, true ]

    assert_equal 1, DevSimulator::Reset.call(clear_defeat: true).cleared_defeat

    assert_equal [ first.id, second.id ], Boss.order(:number).pluck(:id), "the third boss, never played, is gone"
    assert_equal [ true, false ], [ first.reload.defeated?, second.reload.defeated? ], "only the latest defeat was undone"
    assert_equal second, Bosses::Current.live
    assert_nil Boss.find_by(id: third.id)

    DevSimulator::Players.call(count: 1, today: utc_today)
    assert_equal 1, DevSimulator::Reset.call(clear_defeat: true).cleared_defeat
    assert_equal [ first.id ], Boss.pluck(:id)
    assert_equal first, Bosses::Current.live
  end

  test "clear_defeat deletes every boss after the fallen one, newest first, without tripping the one-live-boss index" do
    fell_at = Time.current - 2.days
    @boss.update_columns(defeated_at: fell_at, ended_at: fell_at)
    second = make_boss(spawned_at: fell_at, ended_at: fell_at + 1.day) # ended without falling (a legacy-style row)
    third = make_boss(spawned_at: fell_at + 1.day)

    result = DevSimulator::Reset.call(clear_defeat: true)

    assert_equal 1, result.cleared_defeat
    assert_equal [ @boss.id ], Boss.pluck(:id)
    assert_nil Boss.find_by(id: [ second.id, third.id ])
    assert_nil @boss.reload.ended_at
  end

  test "refuses to undo a defeat whose successor has ships, changes nothing, and still removes the players" do
    DevSimulator::Players.call(count: 1, today: utc_today)
    DevSimulator::Defeat.call
    successor = Bosses::Current.live
    ship_damage(users(:onboarded), HOUR, boss: successor) # a real player's hit

    result = DevSimulator::Reset.call(clear_defeat: true)

    assert_equal [ 1, 0 ], [ result.removed, result.cleared_defeat ]
    assert_match(/#{Regexp.escape(successor.name)} already has ships/, result.undo_refused)
    assert_equal [ @boss.id, successor.id ], Boss.order(:number).pluck(:id)
    assert_not_nil @boss.reload.defeated_at
    assert_equal successor, Bosses::Current.live
    assert_equal 1, Ship.where(boss_id: successor.id).count
  end

  test "clear_defeat with nothing defeated changes nothing" do
    result = DevSimulator::Reset.call(clear_defeat: true)

    assert_equal [ 0, 0, nil ], [ result.removed, result.cleared_defeat, result.undo_refused ]
    assert_equal [ @boss.id ], Boss.pluck(:id)
  end

  test "with nobody to remove it does nothing" do
    result = DevSimulator::Reset.call

    assert_equal 0, result.removed
  end

  test "refuses when the database is not on this machine" do
    DevSimulator::Players.call(count: 1, today: utc_today)
    DevSimulator.define_singleton_method(:effective_host) { "10.0.0.5" }

    assert_raises(DevSimulator::Refused) { DevSimulator::Reset.call }
    assert_equal 1, DevSimulator.players.count
  end
end
