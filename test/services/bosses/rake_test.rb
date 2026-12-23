require "test_helper"
require "rake"
require_relative "../../support/bosses_helper"

# The operator tasks for the boss chain: they print counts and boss names only, and every one is safe to run again.
class Bosses::RakeTest < ActiveSupport::TestCase
  include BossesHelper

  NOW = Time.utc(2026, 12, 1, 12)

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("bosses:seed")
    travel_to NOW
  end

  teardown { travel_back }

  # Runs a task like the command line does and returns [stdout, stderr]. The cable adapter's write queue is not drained here: a task that
  # ends the process calls shutdown on it, which must not stop the pubsub the other tests use.
  def run_task(name)
    task = Rake::Task[name]
    task.reenable
    Rake::Task["bosses:ensure_live"].reenable
    stub_method(ActionCable.server.pubsub, :shutdown, -> { }) { return capture_io { task.invoke } }
  end

  test "bosses:seed seeds the names and the first boss on an empty database, and says so" do
    out, = run_task("bosses:seed")

    assert_equal "bosses:seed names_added=#{Bosses::DefaultNames.all.size} boss_spawned=1 total=1\n", out
    boss = Boss.sole
    assert_equal [ 1, 500, 10_000, NOW ], [ boss.number, boss.hp, boss.hp_per_hour_milli, boss.spawned_at ]
    assert_includes BossName.pluck(:name), boss.name
  end

  test "bosses:seed is safe to repeat: nothing is added, and a name staff deleted does not come back" do
    run_task("bosses:seed")
    BossName.first.destroy!
    names = BossName.count

    out, = run_task("bosses:seed")

    assert_equal "bosses:seed names_added=0 boss_spawned=0 total=1\n", out
    assert_equal [ 1, names ], [ Boss.count, BossName.count ]
  end

  test "bosses:ensure_live starts the chain on an empty database and tells every open page" do
    pubsub = ActionCable.server.pubsub
    pubsub.clear

    out, = run_task("bosses:ensure_live")

    assert_equal "bosses:ensure_live spawned=1\n", out
    assert_equal [ 1, nil ], [ Boss.sole.number, Boss.sole.ended_at ]
    assert_equal Boss.sole.id, JSON.parse(pubsub.broadcasts("boss_stage").last)["boss_id"]
  end

  test "bosses:ensure_live leaves a healthy chain alone" do
    boss = make_boss(spawned_at: NOW - 1.day)

    out, = run_task("bosses:ensure_live")

    assert_equal "bosses:ensure_live spawned=0\n", out
    assert_equal [ boss.id ], Boss.live.pluck(:id)
  end

  test "bosses:ensure_live records a defeat nobody recorded and spawns the successor, once" do
    boss = make_boss(hp: 1, spawned_at: NOW - 1.day)
    ship_damage(users(:onboarded), HOUR, on: NOW - 1.hour, boss: boss) # 10 HP at 10 HP an hour on a 1 HP boss; its own check never ran
    assert_nil boss.reload.defeated_at

    assert_equal "bosses:ensure_live spawned=1\n", run_task("bosses:ensure_live").first
    assert_equal [ NOW, NOW ], [ boss.reload.defeated_at, boss.ended_at ]
    successor = Boss.live.sole
    assert_equal [ 2, NOW ], [ successor.number, successor.spawned_at ]
    assert_equal "bosses:ensure_live spawned=0\n", run_task("bosses:ensure_live").first
    assert_equal 2, Boss.count
  end

  test "bosses:ensure_live never ends a live boss from before the chain, however old: only bosses:cutover does" do
    legacy = make_boss(name: "Old boss", spawned_at: Time.utc(2026, 11, 13))
    Boss.connection.execute("UPDATE bosses SET starts_on = '2026-11-13', ends_on = '2026-11-19', hp_seconds = 1800000, art_key = 'placeholder' WHERE id = #{legacy.id}")

    out, = run_task("bosses:ensure_live")

    assert_equal "bosses:ensure_live spawned=0\n", out
    assert_equal [ [ legacy.id ], nil, nil ], [ Boss.live.pluck(:id), legacy.reload.ended_at, legacy.defeated_at ]
    assert_equal 1, Boss.count
  end

  test "bosses:ensure_live spawns exactly one boss when none is live, however often it runs" do
    make_boss(spawned_at: NOW - 2.days, ended_at: NOW - 1.day) # the chain ended without a successor

    assert_equal "bosses:ensure_live spawned=1\n", run_task("bosses:ensure_live").first
    assert_equal "bosses:ensure_live spawned=0\n", run_task("bosses:ensure_live").first
    assert_equal "bosses:ensure_live spawned=0\n", run_task("bosses:ensure_live").first

    assert_equal [ 2, 1 ], [ Boss.count, Boss.live.count ]
    assert_equal 2, Boss.live.sole.number
  end

  test "bosses:fill_vacancy is the old name of bosses:ensure_live: it works, and warns" do
    out, err = run_task("bosses:fill_vacancy")

    assert_equal "bosses:ensure_live spawned=1\n", out
    assert_match(/bosses:fill_vacancy is now bosses:ensure_live/, err)
    assert_equal 1, Boss.count
  end

  test "bosses:cutover on an empty chain seeds it, starts boss 1 and prints the counts and the boss, no person" do
    out, = run_task("bosses:cutover")

    boss = Boss.sole
    assert_equal "bosses:cutover ships_backfilled=0 claims_backfilled=0 claims_conflicting=0 handed_over=0 boss_id=#{boss.id} boss_number=1 boss_name=#{boss.name}\n", out
    assert_operator BossName.count, :>=, 25
    assert_equal [ boss ], Boss.live.to_a
  end

  test "bosses:cutover is safe to repeat: the second run changes nothing" do
    run_task("bosses:cutover")
    boss = Boss.sole

    out, = run_task("bosses:cutover")

    assert_equal "bosses:cutover ships_backfilled=0 claims_backfilled=0 claims_conflicting=0 handed_over=0 boss_id=#{boss.id} boss_number=1 boss_name=#{boss.name}\n", out
    assert_equal [ boss.id ], Boss.pluck(:id)
    assert_nil boss.reload.ended_at
  end

  test "bosses:cutover hands over a boss from before the chain: it ends undefeated and chain boss 1 starts at once" do
    legacy = make_boss(name: "Old boss", spawned_at: Time.utc(2026, 11, 27))
    # What a boss from the weekly design looks like in the table: the dates are still there.
    Boss.connection.execute("UPDATE bosses SET starts_on = '2026-11-27', ends_on = '2026-12-03', hp_seconds = 1800000, art_key = 'placeholder' WHERE id = #{legacy.id}")

    out, = run_task("bosses:cutover")

    assert_match(/handed_over=1 boss_id=\d+ boss_number=2 /, out)
    assert_equal [ NOW, nil ], [ legacy.reload.ended_at, legacy.defeated_at ]
    successor = Boss.live.sole
    assert_equal [ 2, NOW ], [ successor.number, successor.spawned_at ]
  end
end
