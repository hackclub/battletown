require "test_helper"
require_relative "../../support/bosses_helper"

# The chain lock and the one defeat write. The races themselves are in check_defeat_concurrency_test.rb.
class Bosses::ChainTest < ActiveSupport::TestCase
  include BossesHelper

  AT = Time.utc(2026, 11, 20, 12)

  test "lock! inside a transaction works, can be taken twice by the same transaction and leaves the caller's lock_timeout alone" do
    Boss.connection.execute("SET LOCAL lock_timeout = '7s'")
    Bosses::Chain.lock!
    Bosses::Chain.lock! # reentrant: Spawn.ensure_live calls CheckDefeat, which takes it again
    assert_equal "7s", Boss.connection.select_value("SHOW lock_timeout")
  end

  test "the timeout is the one the test sets, and it goes back to the default afterwards" do
    assert_equal "5s", Bosses::Chain.lock_timeout
    Bosses::Chain.lock_timeout = "250ms"
    assert_equal "250ms", Bosses::Chain.lock_timeout
  ensure
    Bosses::Chain.lock_timeout = nil
    assert_equal "5s", Bosses::Chain.lock_timeout
  end

  test "record_defeat sets defeated_at and ended_at to one instant, once" do
    boss = make_boss
    assert_equal AT, Bosses::Chain.record_defeat(boss, at: AT)
    assert_nil Bosses::Chain.record_defeat(boss, at: AT + 1.hour), "the second caller's UPDATE matches nothing"
    boss.reload
    assert_equal [ AT, AT ], [ boss.defeated_at, boss.ended_at ]
  end

  test "record_defeat never writes an instant before the boss spawned (the database would refuse it)" do
    boss = make_boss(spawned_at: AT)
    assert_equal AT, Bosses::Chain.record_defeat(boss, at: AT - 1.day)
    assert_equal AT, boss.reload.ended_at
  end

  test "record_defeat bumps lock_version so an admin screen opened earlier sees a stale boss" do
    boss = make_boss
    assert_difference -> { boss.reload.lock_version }, 1 do
      Bosses::Chain.record_defeat(boss, at: AT)
    end
  end

  test "a defeat is final: the model refuses to clear or move it" do
    boss = make_boss
    Bosses::Chain.record_defeat(boss, at: AT)
    boss.reload
    boss.defeated_at = nil
    assert_not boss.valid?
  end
end
