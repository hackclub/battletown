require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"

# The chain under real threads on real connections: however many ships, checks and admins bring a boss down together, exactly one defeat and one
# successor are recorded and exactly one boss is live. These commit (no wrapping transaction) and clean up after themselves.
class Bosses::CheckDefeatConcurrencyTest < ActiveSupport::TestCase
  include BossesHelper
  include CoinsHelper
  include ShipsTestSupport

  self.use_transactional_tests = false

  CODED_ON = Date.new(2026, 11, 8)

  setup do
    @users = []
    # The test thread has the query cache on, and other threads' writes do not clear it: reads after the threads finished must hit the database.
    ActiveRecord::Base.connection_pool.disable_query_cache!
  end

  teardown do
    ActiveRecord::Base.connection_pool.enable_query_cache!
    Bosses::Chain.lock_timeout = nil
    User.where(id: @users.map(&:id)).delete_all # the database cascades to their projects, hours and ships
    Boss.delete_all
    BossSetting.delete_all
    BossName.delete_all
    WeekActivity.delete_all
    AnalyticsEvent.where(name: %w[boss_hit boss_defeated boss_spawned ship_submitted]).delete_all
  end

  # A player with a project that has `hours` of coded time, ready to ship.
  def player(hours: 1)
    user = build_user
    @users << user
    project = make_project(user, name: "Race #{SecureRandom.hex(3)}", hackatime: "race-#{SecureRandom.hex(3)}")
    code(user, CODED_ON, hours * HOUR, hackatime: project.hackatime_links.first.hackatime_project)
    [ user, project ]
  end

  def ship_it(project_id) = Ships::Submit.call(project: Project.find(project_id), attributes: ship_attrs, submit: true)

  # Runs the blocks at the same moment on separate connections; each outcome is [:ok, value] or [:error, exception]. A thread takes its
  # connection only after the gate opens, so more threads than the pool holds (5) still start together: the surplus waits for a free one.
  def race(*blocks)
    gate = Queue.new
    ready = Queue.new
    threads = blocks.map do |block|
      Thread.new do
        ready << true
        gate.pop
        ActiveRecord::Base.connection_pool.with_connection { [ :ok, block.call ] }
      rescue StandardError => error
        [ :error, error ]
      ensure
        ActiveRecord::Base.connection_pool.release_connection # code that leased the connection for good would keep it until the thread is reaped
      end
    end
    blocks.size.times { Timeout.timeout(30) { ready.pop } }
    blocks.size.times { gate << true }
    threads.map(&:value)
  end

  def assert_all_ok(outcomes) = assert(outcomes.all? { |kind, _| kind == :ok }, outcomes.select { |kind, _| kind == :error }.map { |_, error| "#{error.class}: #{error.message}" }.inspect)

  def event_count(name, boss) = AnalyticsEvent.where(name: name).where("props @> ?::jsonb", { boss_id: boss.id }.to_json).count

  # ---- 11.1 (1): two ships that each alone kill the boss ----

  test "two simultaneous ships that each alone kill the boss: one defeat, one successor, one ship on each, one event each" do
    boss = make_boss(hp: 10, hp_per_hour_milli: 1000)
    _, first = player(hours: 10)
    _, second = player(hours: 10)

    outcomes = race(-> { ship_it(first.id) }, -> { ship_it(second.id) })

    assert_all_ok outcomes
    ships = outcomes.map(&:last)
    assert(ships.all?(&:persisted?))
    assert_equal 2, Boss.count
    assert_equal 1, Boss.where(ended_at: nil).count
    assert_equal 1, Boss.where.not(defeated_at: nil).count
    dead = Boss.find(boss.id)
    successor = Boss.live.first
    assert_predicate dead, :defeated?
    assert_equal dead.defeated_at, dead.ended_at
    assert_equal dead.ended_at, successor.spawned_at
    assert_equal [ boss.id, successor.id ].sort, ships.map(&:boss_id).sort, "one ship on the dead boss, the other on the successor"
    on_dead, on_successor = ships.partition { |ship| ship.boss_id == boss.id }.flatten
    assert_equal on_successor.coded_seconds * on_successor.damage_multiplier_milli / 1000, Bosses::Damage.for(successor), "only the second ship"
    assert_equal on_dead.coded_seconds, Bosses::Damage.for(dead)
    assert_equal 1, event_count("boss_defeated", dead)
    assert_equal 1, event_count("boss_spawned", successor)
  end

  # ---- 11.1 (2): many ships, each a quarter of the health ----

  test "eight simultaneous ships of a quarter of the health each: every boss that fell fell once, the rest land on the successors, one is live" do
    make_boss(hp: 4, hp_per_hour_milli: 1000)
    BossSetting.current.update!(next_hp: 4, next_hp_per_hour_milli: 1000)
    projects = Array.new(8) { player(hours: 1).last }

    outcomes = race(*projects.map { |project| -> { ship_it(project.id) } })

    assert_all_ok outcomes
    assert_equal 3, Boss.count, "boss 1 and boss 2 fall (four ships each), boss 3 is live and untouched"
    assert_equal 1, Boss.where(ended_at: nil).count
    assert_equal 2, Boss.where.not(defeated_at: nil).count
    assert_equal [ 4, 4, 0 ], Boss.order(:number).map { |boss| Ship.where(boss_id: boss.id).count }
    assert_equal 8, Ship.where(user_id: @users.map(&:id)).where.not(boss_id: nil).count
    Boss.where.not(defeated_at: nil).each { |boss| assert_equal 1, event_count("boss_defeated", boss) }
    assert_equal 2, AnalyticsEvent.where(name: "boss_spawned").count
    assert_equal 0, Bosses::Damage.for(Boss.live.first)
  end

  # ---- 11.1 (3): submits, the safety net and the admin's Start at once ----

  test "ships, ensure_live and the admin's Start racing on a boss at 100% unrecorded make exactly one successor" do
    boss = make_boss(hp: 10, hp_per_hour_milli: 1000)
    user, = player(hours: 1)
    ship_damage(user, 10 * HOUR, multiplier_milli: 1000) # the defeat was never recorded
    projects = Array.new(3) { player(hours: 1).last }

    outcomes = race(*projects.map { |project| -> { ship_it(project.id) } }, *Array.new(3) { -> { Bosses::Spawn.ensure_live } })

    assert_all_ok outcomes
    assert_equal 2, Boss.count
    assert_equal 1, Boss.where(ended_at: nil).count
    assert_predicate boss.reload, :defeated?
    assert_equal boss.ended_at, Boss.live.first.spawned_at
  end

  # ---- 11.1 (4): the database's own backstops ----

  test "the database refuses a second live boss and a conditional defeat runs once" do
    live = make_boss
    assert_raises(ActiveRecord::RecordNotUnique) { Boss.create!(name: "Second", hp: 5, hp_per_hour_milli: 1000, number: 2, spawned_at: Time.current) }

    results = race(*Array.new(4) { -> { Bosses::Chain.record_defeat(Boss.find(live.id), at: Time.current) } })
    assert_all_ok results
    assert_equal 1, results.count { |_, instant| instant }, "exactly one caller's UPDATE matched"
    assert_equal 1, Boss.where.not(defeated_at: nil).count
  end

  # ---- 11.1 (5): failure injection ----

  test "a spawn that fails once leaves the ship saved and attached and the boss undefeated; ensure_live then heals it exactly once" do
    boss = make_boss(hp: 10, hp_per_hour_milli: 1000)
    _, project = player(hours: 10)
    real = Bosses::Spawn.method(:after)
    attempts = 0
    failing = lambda do |*args, **kwargs|
      attempts += 1
      raise "boom" if attempts == 1

      real.call(*args, **kwargs)
    end

    stub_method(Bosses::Spawn, :after, failing) { ship_it(project.id) }

    ship = Ship.find_by!(project_id: project.id)
    assert_equal [ boss.id, "submitted" ], [ ship.boss_id, ship.status ]
    assert_equal [ nil, nil, 1 ], [ boss.reload.defeated_at, boss.ended_at, Boss.count ], "no half defeat"

    healed = Bosses::Spawn.ensure_live
    assert_equal [ 2, true ], [ healed.number, boss.reload.defeated? ]
    assert_nil Bosses::Spawn.ensure_live
    assert_equal 2, Boss.count
  end

  # ---- 11.1 (6): lock order ----

  test "submits racing approvals, rejections, withdrawals and project discards on the same players finish without a deadlock" do
    make_boss(hp: 100_000, hp_per_hour_milli: 1000)
    reviewer = build_user
    @users << reviewer
    # Each player has a submitted ship, a second project with hours ready to ship, and a spare project with nothing on it (to discard).
    players = Array.new(4) do
      user, shipped = player(hours: 2)
      waiting = make_project(user, name: "Waiting #{SecureRandom.hex(3)}", hackatime: "waiting-#{SecureRandom.hex(3)}")
      code(user, CODED_ON + 1, 2 * HOUR, hackatime: waiting.hackatime_links.first.hackatime_project)
      { first: ship_it(shipped.id), waiting: waiting, spare: make_project(user, name: "Spare #{SecureRandom.hex(3)}", hackatime: nil) }
    end
    review = [ ->(ship) { Ships::Approve.call(ship: Ship.find(ship.id), reviewer: User.find(reviewer.id), approved_seconds: ship.coded_seconds) },
               ->(ship) { Ships::Reject.call(ship: Ship.find(ship.id), reviewer: User.find(reviewer.id), reason: "No") },
               ->(ship) { Ships::Withdraw.call(ship: Ship.find(ship.id)) },
               ->(_ship) { nil } ]

    blocks = players.each_with_index.flat_map do |row, index|
      [ -> { ship_it(row[:waiting].id) }, -> { review[index].call(row[:first]) }, -> { Project.find(row[:spare].id).discard! } ]
    end
    outcomes = race(*blocks)

    errors = outcomes.select { |kind, _| kind == :error }.map(&:last)
    assert_empty errors.grep(ActiveRecord::Deadlocked)
    assert_empty errors, errors.map { |error| "#{error.class}: #{error.message}" }.inspect
    assert_equal 4, Ship.where(project_id: players.map { |row| row[:waiting].id }, status: "submitted").count, "every waiting project shipped"
    assert_equal 1, Boss.live.count
  end

  # ---- 11.1 (7): lock timeout ----

  test "when the chain lock is held elsewhere a submit raises Busy and saves nothing" do
    make_boss(hp: 100, hp_per_hour_milli: 1000)
    _, project = player(hours: 2)
    held = Queue.new
    release = Queue.new
    holder = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Boss.transaction do
          Bosses::Chain.lock!
          held << true
          release.pop
        end
      end
    end
    Timeout.timeout(10) { held.pop }
    Bosses::Chain.lock_timeout = "200ms"

    assert_no_difference [ "Ship.count", "Boss.count" ] do
      assert_raises(Ships::Submit::Busy) { ship_it(project.id) }
    end
    assert_equal 0, Ship.where(project_id: project.id).count
    assert_operator Ships::Submit::Busy, :<, Ships::Submit::Refused, "so the page can say try again"
  ensure
    release << true
    holder&.join
  end

  test "Chain.lock! needs an open transaction" do
    assert_raises(RuntimeError) { Bosses::Chain.lock! }
  end

  # ---- 11.1 (8): by boss_id, not by date ----

  test "a ship whose submitted_at is older than a defeat that committed first still attaches to the then-live boss" do
    first = make_boss(hp: 1, hp_per_hour_milli: 1000)
    BossSetting.current.update!(next_hp: 50, next_hp_per_hour_milli: 1000)
    _, killer = player
    ship_it(killer.id)
    successor = Boss.live.first
    assert_not_equal first.id, successor.id

    _, late = player
    old = Time.utc(2026, 11, 10, 12)
    ship = Ships::Submit.call(project: Project.find(late.id), attributes: ship_attrs, submit: true, now: old)

    assert_equal successor.id, ship.boss_id
    assert_operator ship.submitted_at, :<, successor.spawned_at
    assert_equal 1, Bosses::Damage.ships_in(successor).count
  end
end
