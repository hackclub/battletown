require "test_helper"
require_relative "../../support/unshipped_hours_helper"

# The health bar's lighter segment (Bosses::Preview): what everybody's unshipped hours would deal if they were all shipped now.
class Bosses::PreviewTest < ActiveSupport::TestCase
  include UnshippedHoursHelper

  # A Wednesday in week 1; the week before it is before the event, so there is no activity bonus unless a test makes one.
  NOW = Time.utc(2026, 11, 18, 12)

  setup do
    @boss = make_boss(hp: 500, hp_per_hour_milli: 10_000) # 500 HP at 10 HP an hour: a shipped hour is 2% of the bar
    @original_admins = ENV["ADMIN_HCA_UIDS"]
  end

  teardown do
    @original_admins.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_admins
  end

  def preview(now: NOW, **args) = Bosses::Preview.call(@boss, now: now, **args)

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  def with_cache
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    yield
  ensure
    Rails.cache = original
  end

  # [seconds, projects] of the aggregate itself, without the cache or the multiplier.
  def totals = Bosses::Preview.query.first(2)

  def with_ships_config(**changes)
    original = Ships::Config.current
    Ships::Config.instance_variable_set(:@current, original.with(**changes))
    yield
  ensure
    Ships::Config.instance_variable_set(:@current, original)
  end

  # ---- which hours count ----

  test "three projects with two unshipped hours each are 6 hours: 60 HP, 12% of a 500 HP boss" do
    unshipped_projects(3)
    result = preview

    assert_equal [ 6 * HOUR * 10, 12, 3, false ], [ result.hp_seconds, result.percent, result.projects, result.would_defeat ]
  end

  test "the figure is seconds times the multiplier, floored, in HP-seconds" do
    unshipped_projects(3)
    assert_equal [ 6 * HOUR, 3 ], totals
    assert_equal 6 * HOUR * 10, preview.hp_seconds
    assert_equal 6 * HOUR * 13, preview(multiplier_milli: 13_000).hp_seconds
    assert_equal 6 * HOUR * 13 / 10, preview(multiplier_milli: 1_300).hp_seconds
    assert_equal 6 * HOUR * 12_345 / 1000, preview(multiplier_milli: 12_345).hp_seconds, "floored once, over the whole sum"
  end

  test "an archived project is ignored, whatever it holds" do
    unshipped_projects(3)
    archived = unshipped_project("arch", seconds: 10 * HOUR)
    archived.update_columns(status: "archived", active: false)
    assert_equal [ 6 * HOUR, 3 ], totals
  end

  test "a project with a ship waiting for review is ignored, a draft does not block" do
    unshipped_projects(3)
    waiting = unshipped_project("wait", seconds: 5 * HOUR)
    submit_ship(waiting)
    drafted = unshipped_project("draft", seconds: 4 * HOUR)
    submit_ship(drafted, submit: false)

    # The waiting one's hours are on a ship (counted as damage, not here); the draft's hours are still unshipped.
    assert_equal [ 10 * HOUR, 4 ], totals
  end

  test "a project below the minimum is ignored, never summed" do
    unshipped_projects(3)
    unshipped_project("tiny", seconds: Ships::Config.current.min_seconds - 1)
    assert_equal [ 6 * HOUR, 3 ], totals
    unshipped_project("exact", seconds: Ships::Config.current.min_seconds)
    assert_equal [ 7 * HOUR, 4 ], totals
  end

  test "a project with no Hackatime link has nothing to ship" do
    unshipped_projects(3)
    user = make_coder("nolink")
    Project.create!(user: user, name: "Unlinked", kind: "game")
    HourEntry.create!(user: user, local_date: CODED_ON, seconds: 3 * HOUR, source: "manual", note: "test", idempotency_key: SecureRandom.hex(8))
    assert_equal [ 6 * HOUR, 3 ], totals
  end

  test "staff, simulated players and listed testers are left out" do
    unshipped_projects(3)
    staff = make_coder("staff")
    ENV["ADMIN_HCA_UIDS"] = staff.hca_uid
    unshipped_project("staff", seconds: 3 * HOUR, user: staff)
    unshipped_project("sim", seconds: 3 * HOUR, user: make_coder("sim", hca_uid: "sim!one"))
    unshipped_project("flag", seconds: 3 * HOUR, user: make_coder("flag").tap { |user| user.update_columns(analytics_excluded: true) })

    assert_equal [ 6 * HOUR, 3 ], totals
  end

  # ---- the development demo: the event simulator's players ----

  # Fakes Rails.env. game.yml has no `development:` section, so a config first read under the faked name would be the shared one (with
  # ships.project_time_from set), and the memo would outlive the test and zero every later ship's hours in this process. So the test's own
  # config is read first, and put back after.
  def with_env(name)
    original = Rails.env
    ships_config = Ships::Config.current
    Rails.env = name
    yield
  ensure
    Rails.env = original
    Ships::Config.instance_variable_set(:@current, ships_config) if ships_config
  end

  def simulate(players, **options) = DevSimulator::Players.call(count: players, today: Date.current, random: Random.new(7), **options)

  # Players whose today minutes are at least the ship minimum (the bands cycle: 15-29, 30-59, then 60 minutes and more), so the first three players
  # are under it and the rest are over: ask for enough of them.
  def simulated_with_hours(count = 8) = simulate(count)

  test "production: simulated players stay out, whatever the database, and the aggregate is the real people's alone" do
    unshipped_projects(3)
    simulated_with_hours
    %w[production test].each do |env|
      with_env(env) do
        assert_not Bosses::Preview.simulated_counted?, env
        assert_equal [ 6 * HOUR, 3 ], Bosses::Preview.query, "#{env}: only the three real people"
      end
    end
  end

  test "production never counts them even when the database looks local: simulated players alone show nothing" do
    simulated_with_hours
    with_env("production") { assert_nil preview, "no real people: nothing to show" }
    with_env("development") do
      stub_method(DevSimulator, :local_database?, ->(*) { false }) { assert_not Bosses::Preview.simulated_counted?, "a remote database in development" }
      assert Bosses::Preview.simulated_counted?
    end
  end

  test "in development on a local database the simulator's players give the bar something to show" do
    with_env("development") do
      simulate(2) # the first two are under the ship minimum (15 to 59 minutes): nothing to count
      assert_nil preview
      simulated_with_hours
      result = preview
      assert result, "simulated players with at least the minimum each show"
      assert_operator result.projects, :>=, 3
      assert_operator result.hp_seconds, :>, 0
    end
  end

  test "in development, real people and simulated ones add up in the one figure" do
    with_env("development") do
      simulated_with_hours
      sim_only = Bosses::Preview.query
      unshipped_projects(3)
      real = Bosses::Preview.query
      assert_equal [ sim_only[0] + 6 * HOUR, sim_only[1] + 3 ], real
    end
  end

  test "the demo counts only simulated players' unnamed minutes: a real person's unnamed hours are still nothing" do
    with_env("development") do
      simulated_with_hours
      before = Bosses::Preview.query
      real = make_coder("unnamed")
      HourEntry.create!(user: real, local_date: Date.current, seconds: 5 * HOUR, source: "manual", note: "x", idempotency_key: SecureRandom.hex(6))
      assert_equal before, Bosses::Preview.query, "only simulated players' unnamed minutes"
    end
  end

  test "a player who is not identity-verified counts: they may ship" do
    unshipped_projects(3)
    unshipped_project("unv", seconds: 2 * HOUR, user: make_coder("unv", verification_status: "needs_submission"))
    assert_equal [ 8 * HOUR, 4 ], totals
  end

  test "a rejected or a withdrawn ship gives its hours back, an approved or waiting one does not" do
    reviewer = users(:onboarded)
    rejected = unshipped_project("rej", seconds: 2 * HOUR)
    ship = submit_ship(rejected)
    withdrawn = unshipped_project("wd", seconds: 2 * HOUR)
    mine = submit_ship(withdrawn)
    approved = unshipped_project("ap", seconds: 2 * HOUR)
    other = submit_ship(approved)
    assert_equal [ 0, 0 ], totals

    Ships::RequestChanges.call(ship: ship, reviewer: reviewer, todos: [ Ships::Config.current.changes_needed_reasons.first ])
    Ships::Withdraw.call(ship: mine)
    Ships::Approve.call(ship: other, reviewer: reviewer, approved_seconds: 2 * HOUR, reduction_reason: "Fewer hours")

    assert_equal [ 4 * HOUR, 2 ], totals
  end

  test "a ship sent back after its boss fell is left out of the bar: its hours deal no second hit" do
    reviewer = users(:onboarded)
    project = unshipped_project("spent", seconds: 2 * HOUR)
    ship = submit_ship(project)
    ship.boss.update_columns(defeated_at: Time.current, ended_at: Time.current)
    make_boss(hp: 500)
    kept = unshipped_project("kept", seconds: 2 * HOUR)
    freed = submit_ship(kept)
    Ships::RequestChanges.call(ship: freed, reviewer: reviewer, todos: [ Ships::Config.current.changes_needed_reasons.first ]) # on the live successor: gives its hours back

    Ships::RequestChanges.call(ship: ship, reviewer: reviewer, todos: [ Ships::Config.current.changes_needed_reasons.first ])

    assert ship.reload.boss_counted
    assert_not ship.hours_spent
    assert_not freed.reload.boss_counted
    assert_equal [ 2 * HOUR, 1 ], totals
  end

  test "only dates after the last ship's window count, per Hackatime name, and moving a link does not ship the same hours twice" do
    owner = make_coder("mover")
    first = make_project(owner, name: "First", hackatime: "moved-name")
    code(owner, CODED_ON, 2 * HOUR, hackatime: "moved-name")
    submit_ship(first)
    Ships::Withdraw.call(ship: first.ships.last) # leaves the window free again: all of it counts
    assert_equal [ 2 * HOUR, 1 ], totals
    submit_ship(first)
    assert_equal [ 0, 0 ], totals

    # The name now belongs to another project: the covered date does not come back, a later one counts.
    second = make_project(owner, name: "Second", hackatime: nil)
    first.hackatime_links.update_all(project_id: second.id)
    code(owner, CODED_ON, 1 * HOUR, hackatime: "moved-name") # same date as the shipped window: covered
    code(owner, CODED_ON + 1, 90 * 60, hackatime: "moved-name")
    assert_equal [ 90 * 60, 1 ], totals
  end

  test "a ship saved before names were recorded covers the names linked to its own project" do
    owner = make_coder("legacy")
    project = make_project(owner, name: "Legacy", hackatime: "legacy-name")
    code(owner, CODED_ON, 3 * HOUR, hackatime: "legacy-name")
    ship = submit_ship(project)
    ship.update_columns(hackatime_projects: [])
    Ships::Approve.call(ship: ship, reviewer: users(:onboarded), approved_seconds: 3 * HOUR)
    code(owner, CODED_ON + 1, 2 * HOUR, hackatime: "legacy-name")

    assert_equal [ 2 * HOUR, 1 ], totals
  end

  test "the program's project time cutoff and the player's first counted date both apply" do
    owner = make_coder("cutoff", created_at: Time.utc(2026, 11, 14, 8), signed_up_on: Date.new(2026, 11, 14))
    project = make_project(owner, name: "Cut", hackatime: "cut")
    code(owner, Date.new(2026, 11, 13), 5 * HOUR, hackatime: "cut") # before they signed up: counts for nothing
    code(owner, Date.new(2026, 11, 14), 1 * HOUR, hackatime: "cut")
    code(owner, Date.new(2026, 11, 16), 2 * HOUR, hackatime: "cut")
    assert_equal [ 3 * HOUR, 1 ], totals

    with_ships_config(project_time_from: Date.new(2026, 11, 15)) { assert_equal [ 2 * HOUR, 1 ], totals }
    assert project.reload.hackatime_links.any?
  end

  test "a date whose net total is not positive counts for nothing, and an adjustment lowers the day" do
    owner = make_coder("adjust")
    make_project(owner, name: "Adjust", hackatime: "adj")
    code(owner, CODED_ON, 2 * HOUR, hackatime: "adj")
    adjust(owner, CODED_ON, -2 * HOUR, hackatime: "adj") # cancelled out: the whole day is gone
    code(owner, CODED_ON + 1, 3 * HOUR, hackatime: "adj")
    adjust(owner, CODED_ON + 1, -1 * HOUR, hackatime: "adj") # a smaller day, still positive
    adjust(owner, CODED_ON + 2, -1 * HOUR, hackatime: "adj") # negative on its own: never subtracts from another day
    assert_equal [ 2 * HOUR, 1 ], totals
  end

  test "hours from every linked name of one project add up" do
    owner = make_coder("two")
    project = make_project(owner, name: "Two names", hackatime: "name-a")
    project.hackatime_links.create!(user_id: owner.id, hackatime_project: "name-b", link_method: "manual")
    code(owner, CODED_ON, 30 * 60, hackatime: "name-a")
    code(owner, CODED_ON, 45 * 60, hackatime: "name-b")
    code(owner, CODED_ON, 3 * HOUR, hackatime: "someone-elses-name")
    assert_equal [ 75 * 60, 1 ], totals
  end

  # ---- the SQL equals the ship rules ----

  test "parity: the aggregate equals the sum of Ships::Window over the projects that pass the same filters" do
    reviewer = users(:onboarded)
    # Plain projects, one with two names and a day that nets out.
    unshipped_projects(2, prefix: "plain")
    multi_owner = make_coder("multi")
    multi = make_project(multi_owner, name: "Multi", hackatime: "multi-a")
    multi.hackatime_links.create!(user_id: multi_owner.id, hackatime_project: "multi-b", link_method: "manual")
    code(multi_owner, CODED_ON, 2 * HOUR, hackatime: "multi-a")
    code(multi_owner, CODED_ON + 1, 2 * HOUR, hackatime: "multi-b")
    adjust(multi_owner, CODED_ON + 1, -2 * HOUR, hackatime: "multi-b") # nets out
    code(multi_owner, CODED_ON + 2, 90 * 60, hackatime: "multi-b")
    adjust(multi_owner, CODED_ON + 6, -1 * HOUR, hackatime: "multi-b") # a negative day never takes from the others
    # An approved ship, then more hours, one name not covered by it.
    shipped = unshipped_project("shipped", seconds: 2 * HOUR)
    approved = submit_ship(shipped)
    Ships::Approve.call(ship: approved, reviewer: reviewer, approved_seconds: 2 * HOUR, reduction_reason: "Fewer hours")
    code(shipped.user, CODED_ON + 3, 2 * HOUR, hackatime: "pv-shipped")
    # Rejected and withdrawn give hours back; a draft counts.
    rejected = unshipped_project("rejected", seconds: 2 * HOUR)
    Ships::RequestChanges.call(ship: submit_ship(rejected), reviewer: reviewer, todos: [ Ships::Config.current.changes_needed_reasons.first ])
    withdrawn = unshipped_project("withdrawn", seconds: 2 * HOUR)
    Ships::Withdraw.call(ship: submit_ship(withdrawn))
    drafted = unshipped_project("drafted", seconds: 2 * HOUR)
    submit_ship(drafted, submit: false)
    # A legacy ship with no names, and a link moved to another project after a ship.
    legacy = unshipped_project("legacy", seconds: 3 * HOUR)
    legacy_ship = submit_ship(legacy)
    legacy_ship.update_columns(hackatime_projects: [])
    Ships::Approve.call(ship: legacy_ship, reviewer: reviewer, approved_seconds: 3 * HOUR, reduction_reason: "Fewer hours")
    code(legacy.user, CODED_ON + 4, 2 * HOUR, hackatime: "pv-legacy")
    moved = unshipped_project("moved", seconds: 2 * HOUR)
    Ships::Approve.call(ship: submit_ship(moved), reviewer: reviewer, approved_seconds: 2 * HOUR)
    destination = make_project(moved.user, name: "Destination", hackatime: nil)
    moved.hackatime_links.update_all(project_id: destination.id)
    code(moved.user, CODED_ON, 1 * HOUR, hackatime: "pv-moved")
    code(moved.user, CODED_ON + 5, 2 * HOUR, hackatime: "pv-moved")
    # Everything that must be left out.
    unshipped_project("archived", seconds: 4 * HOUR).update_columns(status: "archived", active: false)
    submit_ship(unshipped_project("waiting", seconds: 4 * HOUR))
    unshipped_project("tiny", seconds: 30 * 60)
    unshipped_project("sim", seconds: 4 * HOUR, user: make_coder("sim", hca_uid: "sim!parity"))

    expected = Project.includes(:user).where(status: "active").select do |project|
      project.hackatime_links.exists? && !project.ships.exists?(status: "submitted") && !Analytics::Exclusion.uid?(project.user.hca_uid)
    end.sum do |project|
      seconds = Ships::Window.call(project).seconds
      seconds >= Ships::Config.current.min_seconds ? seconds : 0
    end
    projects = Project.where(status: "active").select do |project|
      project.hackatime_links.exists? && !project.ships.exists?(status: "submitted") && !Analytics::Exclusion.uid?(project.user.hca_uid) &&
        Ships::Window.call(project).seconds >= Ships::Config.current.min_seconds
    end.size

    assert_operator expected, :>, 0
    assert_equal [ expected, projects ], totals
  end

  # ---- the multiplier, the cap, the percent ----

  test "the segment uses the multiplier a ship would get now, activity bonus included" do
    unshipped_projects(3) # 6 hours
    week_one = Time.utc(2026, 11, 14, 12)
    ship_damage(users(:onboarded), 100 * HOUR, on: week_one, multiplier_milli: 1000) # 100 shipped hours in week 1: two steps, +20%
    week_two = Time.utc(2026, 11, 25, 12)
    multiplier = Bosses::Multiplier.for(@boss, at: week_two)
    assert_equal 12_000, multiplier

    result = Bosses::Preview.call(@boss, now: week_two, damage: 0)
    assert_equal 6 * HOUR * 12, result.hp_seconds
    assert_equal 14, result.percent # 72 HP of 500 HP
  end

  test "it is capped at the health left, and says so when it would be enough to defeat the boss" do
    unshipped_projects(3, seconds: 20 * HOUR) # 60 hours: 600 HP at x10, more than the boss has
    result = preview
    assert result.would_defeat
    assert_equal 500 * HOUR, result.hp_seconds
    assert_equal 100, result.percent

    ship_damage(users(:onboarded), 30 * HOUR, multiplier_milli: 10_000) # 300 HP already dealt
    damaged = Bosses::Preview.call(@boss, now: NOW, damage: Bosses::Damage.for(@boss))
    assert damaged.would_defeat
    assert_equal 200 * HOUR, damaged.hp_seconds
    assert_equal 40, damaged.percent, "the rest of the bar and no more: 60% damage plus 40% is the whole bar"
  end

  test "the percent is the difference of two floors, so the bar never claims progress it has not made" do
    unshipped_projects(3, seconds: 1 * HOUR) # 3 hours: 30 HP, 6%
    assert_equal 6, preview.percent
    # 499.9 HP of damage: 99%. The segment cannot push it past the 100% that only a real defeat reaches.
    almost = @boss.hp_seconds - 10
    result = Bosses::Preview.call(@boss, now: NOW, damage: almost)
    assert result.would_defeat
    assert_equal 1, result.percent
    assert_equal 10, result.hp_seconds
    # Two floors: 33.2% plus 0.6% is 33.8%, which still reads 33: the segment is 0 wide, not 1.
    small = Bosses::Preview.call(@boss, now: NOW, damage: 166 * HOUR, multiplier_milli: 1000)
    assert_equal [ 3 * HOUR, 0 ], [ small.hp_seconds, small.percent ]
  end

  test "less than one HP is not shown" do
    unshipped_projects(3, seconds: Ships::Config.current.min_seconds)
    assert_equal 3 * Ships::Config.current.min_seconds, totals.first
    assert preview, "three hours at x10 is 30 HP"
    assert_nil preview(multiplier_milli: 100), "0.3 of an HP is not worth a segment"
  end

  test "a boss that already has all its health dealt has nothing to preview" do
    unshipped_projects(3)
    assert_nil Bosses::Preview.call(@boss, now: NOW, damage: @boss.hp_seconds)
  end

  # ---- privacy ----

  test "one player's qualifying unshipped hours show: there is no minimum number of players" do
    unshipped_project("solo", seconds: 2 * HOUR)
    result = preview
    assert_equal [ 2 * HOUR * 10, 4, 1, false ], [ result.hp_seconds, result.percent, result.projects, result.would_defeat ]
    assert_equal [ 2 * HOUR, 1 ], Bosses::Preview.query
  end

  test "one player with several projects shows, all their projects summed" do
    owner = make_coder("solo")
    3.times { |index| unshipped_project("solo#{index}", user: owner, hackatime: "solo-#{index}") }
    assert_equal [ 6 * HOUR, 3 ], Bosses::Preview.query
    assert_equal 6 * HOUR * 10, preview.hp_seconds
  end

  test "no hours, or only hours that do not count, is nothing to show" do
    assert_nil preview, "zero hours"
    unshipped_project("tiny", seconds: Ships::Config.current.min_seconds - 1)
    assert_nil preview, "below the minimum a ship needs"
    assert_equal [ 0, 0 ], Bosses::Preview.query
  end

  test "only staff, simulated players and listed testers: nothing to show, even though the floor is gone" do
    staff = make_coder("staff")
    ENV["ADMIN_HCA_UIDS"] = staff.hca_uid
    unshipped_project("staff", seconds: 3 * HOUR, user: staff)
    unshipped_project("sim", seconds: 3 * HOUR, user: make_coder("sim", hca_uid: "sim!one"))
    unshipped_project("flag", seconds: 3 * HOUR, user: make_coder("flag").tap { |user| user.update_columns(analytics_excluded: true) })
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = "ident!pvlisted"
    unshipped_project("listed", seconds: 3 * HOUR, user: make_coder("listed"))

    assert_equal [ 0, 0 ], Bosses::Preview.query
    assert_nil preview
  ensure
    ENV.delete("ANALYTICS_EXCLUDE_HCA_UIDS")
  end

  test "the aggregate runs under its own statement timeout, which is put back afterwards" do
    before = ApplicationRecord.connection.select_value("SHOW statement_timeout")
    reads_its_own_timeout = ->(*) do
      "SELECT EXTRACT(epoch FROM current_setting('statement_timeout')::interval)::bigint AS total_seconds, 0 AS projects"
    end
    stub_method(Bosses::Preview, :sql_for, reads_its_own_timeout) { assert_equal [ 3, 0 ], Bosses::Preview.query }
    assert_equal before, ApplicationRecord.connection.select_value("SHOW statement_timeout")
  end

  test "a query that runs past the timeout gives no preview and no error, and is not cached" do
    unshipped_projects(3)
    with_cache do
      stub_method(Bosses::Preview, :sql_for, ->(*) { "SELECT pg_sleep(4), 7200 AS total_seconds, 3 AS projects" }) do
        assert_nil Bosses::Preview.call(@boss, now: NOW, damage: 0, multiplier_milli: 10_000)
      end
      assert_nil Rails.cache.read("bosses/preview/#{@boss.id}")
      assert preview(damage: 0, multiplier_milli: 10_000), "the next call works again (the aborted query left no broken transaction behind)"
    end
  end

  test "the result and the cached value hold two integers and a flag, nothing about anybody" do
    unshipped_projects(3)
    with_cache do
      result = preview
      assert_equal %i[hp_seconds percent projects would_defeat], result.to_h.keys.sort
      cached = Rails.cache.read("bosses/preview/#{@boss.id}")
      assert_equal [ 6 * HOUR, 3 ], cached
      dump = [ result.to_h, cached ].inspect
      User.pluck(:email, :display_name, :hca_uid, :slack_id, :public_slug).flatten.compact.each { |word| assert_not_includes dump, word }
    end
  end

  # ---- cost and cache ----

  test "one aggregate query, and none at all on a cache hit" do
    unshipped_projects(3)
    with_cache do
      assert_equal 1, aggregate_queries { preview(damage: 0, multiplier_milli: 10_000) }
      assert_equal 0, count_queries { preview(damage: 0, multiplier_milli: 10_000) }
    end
  end

  # The aggregate has its own shape, so count only it (the stage's other queries read the ledger too).
  def aggregate_queries
    count = 0
    counter = ->(*, payload) { count += 1 if payload[:sql].include?("per_project") }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  test "fifty viewers polling inside the window cost one aggregate query, whoever they are" do
    unshipped_projects(3)
    with_cache do
      queries = aggregate_queries do
        50.times { |index| Bosses::Presenter.new(user: (users(:onboarded) if index.even?), now: NOW).preview }
      end
      assert_equal 1, queries
    end
  end

  test "the cache key is per boss, never per viewer, and a successor has its own" do
    unshipped_projects(3)
    with_cache do
      Bosses::Presenter.new(user: users(:onboarded), now: NOW).preview
      assert Rails.cache.exist?("bosses/preview/#{@boss.id}")
      assert_equal 0, aggregate_queries { Bosses::Presenter.new(user: users(:new_user), now: NOW).preview }, "another viewer reads the same figure"

      @boss.update!(ended_at: Time.utc(2026, 11, 15), defeated_at: Time.utc(2026, 11, 15))
      successor = make_boss(spawned_at: Time.utc(2026, 11, 15))
      assert_not Rails.cache.exist?("bosses/preview/#{successor.id}")
      Bosses::Preview.call(successor, now: NOW, damage: 0, multiplier_milli: 10_000)
      assert Rails.cache.exist?("bosses/preview/#{successor.id}")
    end
  end

  test "forget drops the figure, so the next reader sees hours that arrived or left" do
    unshipped_projects(3)
    with_cache do
      assert_equal 6 * HOUR * 10, preview.hp_seconds
      unshipped_project("late", seconds: 1 * HOUR)
      assert_equal 6 * HOUR * 10, preview.hp_seconds, "the shared figure stands for its window"
      Bosses::Preview.forget(@boss)
      assert_equal 7 * HOUR * 10, preview.hp_seconds
    end
  end

  test "submitting a ship drops the figure first, so the broadcast does not count its hours twice" do
    projects = unshipped_projects(4)
    with_cache do
      assert_equal [ 8 * HOUR, 4 ], Bosses::Preview.totals(@boss)
      submit_ship(projects.first) # Ships::Submit tells Bosses::Live, which forgets and then broadcasts
      assert_equal [ 6 * HOUR, 3 ], Rails.cache.read("bosses/preview/#{@boss.id}"), "recomputed without the hours that are on the ship now"
    end
  end

  test "an error gives nil, is logged by class only, and is never cached" do
    unshipped_projects(3)
    with_cache do
      logged = StringIO.new
      original = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(logged)
      begin
        stub_method(Bosses::Preview, :query, -> { raise ActiveRecord::StatementInvalid, "boom with secret@example.org" }) do
          assert_nil preview
        end
      ensure
        Rails.logger = original
      end
      assert_includes logged.string, "ActiveRecord::StatementInvalid"
      assert_not_includes logged.string, "secret@example.org"
      assert_nil Rails.cache.read("bosses/preview/#{@boss.id}")
      assert preview, "the next call works again"
    end
  end

  test "nothing coded and nothing to preview is nil" do
    assert_nil preview
  end
end
