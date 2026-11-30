require "test_helper"
require_relative "../../support/bosses_helper"

# Real threads on real connections, so these tests commit (no wrapping transaction) and clean up after themselves.
class Bosses::CheckDefeatConcurrencyTest < ActiveSupport::TestCase
  include BossesHelper

  self.use_transactional_tests = false

  THREADS = 4

  setup do
    @users = Array.new(THREADS) { |index| User.create!(hca_uid: "ident!boss-race-#{index}-#{SecureRandom.hex(4)}", time_zone: "UTC", created_at: 1.year.ago) }
    @date = Time.current.utc.to_date
    @boss = make_boss(starts_on: friday_on_or_before(@date), hp_seconds: 1_000)
  end

  teardown do
    Boss.where(id: @boss.id).delete_all
    User.where(id: @users.map(&:id)).delete_all # the database cascades to their projects and ships
  end

  def in_threads(count)
    gate = Queue.new
    threads = Array.new(count) do |index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          gate.pop
          yield index
        end
      end
    end
    count.times { gate << :go }
    threads.map(&:value)
  end

  test "several simultaneous ships that cross the health set defeated_at exactly once" do
    in_threads(THREADS) do |index|
      Bosses::CheckDefeat.for_ship(ship_damage(User.find(@users[index].id), 600, on: Time.current))
    end

    assert_equal 2_400, Bosses::Damage.for(@boss)
    assert @boss.reload.defeated?
    first = @boss.defeated_at

    # Re-running the check from many threads changes nothing.
    results = in_threads(THREADS) { Bosses::CheckDefeat.call(Boss.find(@boss.id)) }
    assert_equal [ false ] * THREADS, results
    assert_equal first, @boss.reload.defeated_at
  end

  test "of several simultaneous direct checks exactly one records the defeat" do
    @users.each { |user| ship_damage(user, 600, on: Time.current) }

    results = in_threads(THREADS) { Bosses::CheckDefeat.call(Boss.find(@boss.id)) }

    assert_equal 1, results.count(true)
    assert_equal THREADS - 1, results.count(false)
    assert @boss.reload.defeated?
  end

  test "two ships that only together cross the health are both seen by the last check" do
    in_threads(2) do |index|
      Bosses::CheckDefeat.for_ship(ship_damage(User.find(@users[index].id), 600, on: Time.current))
    end

    assert @boss.reload.defeated?, "600 + 600 >= 1000"
  end
end

# The next boss: however many ships and threads bring the boss down together, exactly one successor spawns, and there are never two live bosses.
class Bosses::SpawnConcurrencyTest < ActiveSupport::TestCase
  include BossesHelper

  self.use_transactional_tests = false

  THREADS = 6

  setup do
    @users = Array.new(THREADS) { |index| User.create!(hca_uid: "ident!spawn-race-#{index}-#{SecureRandom.hex(4)}", time_zone: "UTC", created_at: 1.year.ago) }
    @date = Time.current.utc.to_date
    @a = make_boss(starts_on: friday_on_or_before(@date), hp_seconds: 1_000, name: "Racing A")
    @b = make_boss(starts_on: friday_on_or_before(@date) + 7, hp_seconds: 5_000, name: "Racing B")
    @c = make_boss(starts_on: friday_on_or_before(@date) + 14, hp_seconds: 5_000, name: "Racing C")
    # A is live right now only when its window is open: it started this Friday or earlier, so it is.
  end

  teardown do
    Boss.delete_all # no test database has bosses of its own; one left behind would overlap the next test's
    User.where(id: @users.map(&:id)).delete_all
    AnalyticsEvent.where(name: %w[boss_defeated boss_spawned]).delete_all
  end

  def in_threads(count)
    gate = Queue.new
    threads = Array.new(count) do |index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          gate.pop
          yield index
        end
      end
    end
    count.times { gate << :go }
    threads.map(&:value)
  end

  def assert_one_live_boss_at(instant)
    assert_equal 1, Boss.live_at(instant).count, "exactly one boss is live"
  end

  test "ships that all kill the boss at once spawn exactly one successor, one defeat, one event each" do
    ships = @users.map { |user| ship_damage(user, 900, on: Time.current) }
    results = in_threads(THREADS) { |index| Bosses::CheckDefeat.for_ship(ships[index]) }

    assert_equal 1, results.count(true), "one ship is credited with the kill"
    assert_equal 1, Boss.where.not(defeated_at: nil).where(id: [ @a.id, @b.id, @c.id ]).count
    spawned = Boss.where(id: [ @a.id, @b.id, @c.id ]).where.not(spawned_at: nil)
    assert_equal [ @b.id ], spawned.pluck(:id), "the earliest queued boss, once"
    assert_equal @b.reload.spawned_at, @a.reload.closed_at
    assert_nil @c.reload.spawned_at
    assert_one_live_boss_at(@b.spawned_at + 1.second)
    assert_equal 1, AnalyticsEvent.where(name: "boss_defeated").where("props @> ?::jsonb", { boss_id: @a.id }.to_json).count
    assert_equal 1, AnalyticsEvent.where(name: "boss_spawned").where("props @> ?::jsonb", { boss_id: @b.id }.to_json).count
  end

  test "direct checks, the vacancy safety net and an admin-style add from other threads leave exactly one live boss" do
    @b.destroy!
    @c.destroy! # nobody is queued when the boss falls (a queued boss would spawn early and take the added week)
    ship_damage(@users.first, 1_500, on: Time.current)
    in_threads(THREADS) do |index|
      case index % 3
      when 0 then Bosses::CheckDefeat.call(Boss.find(@a.id))
      when 1 then Bosses::Spawn.fill_vacancy
      else
        make_boss(starts_on: friday_on_or_before(@date) + 7, hp_seconds: 5_000, name: "Racing B again") if Boss.where(starts_on: friday_on_or_before(@date) + 7).none?
        Bosses::Spawn.fill_vacancy
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, ActiveRecord::ExclusionViolation
      nil # two threads added the same week: the second is refused, as the admin form would
    end
    Bosses::Spawn.fill_vacancy # whatever was left for the safety net

    successor = Boss.where(starts_on: friday_on_or_before(@date) + 7).first
    assert_not_nil successor.spawned_at, "the added boss took over"
    assert_equal successor.spawned_at, @a.reload.closed_at
    assert_equal 1, Boss.where.not(spawned_at: nil).count
    assert_one_live_boss_at(successor.spawned_at + 1.second)
  end

  test "the database refuses two live bosses whatever the code does" do
    @a.update_columns(defeated_at: Time.current - 1.hour, closed_at: Time.current - 30.minutes)
    assert_raises(ActiveRecord::ExclusionViolation) do
      Boss.where(id: @b.id).update_all(spawned_at: @a.reload.closed_at - 5.minutes) # would start before A's window ends
    end
  end
end
