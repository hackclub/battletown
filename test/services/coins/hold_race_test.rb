require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"

# An approval racing a defeat, on two real connections, in both orders. The approval holds the boss row FOR SHARE until it commits and the defeat's UPDATE of that
# row waits for it, so a hold is never left behind an ended boss and no coin is credited twice. The defeat here is Bosses::Chain.record_defeat (the statement
# Bosses::CheckDefeat runs under the chain lock) with the release hook, without the damage arithmetic. These commit and clean up after themselves.
class Coins::HoldRaceTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include BossesHelper
  include CoinsHelper
  include ShipsTestSupport

  self.use_transactional_tests = false

  setup do
    ActiveRecord::Base.connection_pool.disable_query_cache!
    Flipper.enable(:coin_hold)
    @user = build_user
    @boss = make_boss(name: "Gary", spawned_at: Time.utc(2026, 11, 1))
    project = make_project(@user, name: "Race", hackatime: "race")
    @ship = Ship.create!(user: @user, project: project, status: "approved", description: "d", repo_url: REPO, coded_seconds: HOUR, approved_seconds: HOUR, boss_id: @boss.id,
                         window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => HOUR },
                         submitted_at: Time.utc(2026, 11, 10, 12), reviewed_at: Time.utc(2026, 11, 11, 12))
  end

  teardown do
    ActiveRecord::Base.connection_pool.enable_query_cache!
    User.where(id: @user.id).delete_all # its holds, ledger rows and ships go with it
    Ship.where.not(boss_id: nil).update_all(boss_id: nil)
    CoinHold.delete_all
    Boss.delete_all
  end

  def in_thread(&block)
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection(&block)
    ensure
      ActiveRecord::Base.connection_pool.release_connection
    end
  end

  def approve_credit(after_credit: nil)
    ActiveRecord::Base.transaction do
      entry = Coins::Hold.credit(user: @user, amount: 10, kind: "ship_approval", idempotency_key: "ship_approval:Ship:#{@ship.id}", ship: @ship, created_by: "ship_approval")
      after_credit&.call
      entry
    end
  end

  def defeat(after_update: nil)
    ActiveRecord::Base.transaction do
      Bosses::Chain.lock!
      at = Bosses::Chain.record_defeat(Boss.find(@boss.id), at: Time.utc(2026, 11, 20, 12))
      after_update&.call
      Coins::Hold.release_after_commit(@boss)
      at
    end
  end

  test "approval first, then the defeat: the hold is written, the defeat waits for it, and the release pays it once" do
    held = Queue.new
    waited = nil
    approver = in_thread { approve_credit(after_credit: -> { held << true; sleep 1.0 }) }
    Timeout.timeout(20) { held.pop }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    defeater = in_thread { defeat.tap { waited = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started } }

    entry = approver.value
    assert_not_nil defeater.value, "the defeat went through once the approval committed"
    assert_kind_of CoinHold, entry
    assert_operator waited, :>, 0.5, "the defeat's UPDATE waited for the approval's share lock"
    assert_not_nil Boss.find(@boss.id).ended_at
    assert_equal 1, CoinHold.waiting.where(boss_id: @boss.id).count, "the hold is there for the release to find"
    assert_equal 0, CoinTransaction.where(user_id: @user.id).count

    perform_enqueued_jobs
    assert_equal 0, CoinHold.waiting.count
    assert_equal 10, Coins::Balance.total(@user)
    Coins::Hold.release_boss(Boss.find(@boss.id))
    assert_equal [ 10 ], [ Coins::Balance.total(@user) ], "a second release pays nothing more"
  end

  test "defeat first, then the approval: the approval waits for the defeat and credits at once, with no hold" do
    updated = Queue.new
    defeater = in_thread { defeat(after_update: -> { updated << true; sleep 1.0 }) }
    Timeout.timeout(20) { updated.pop }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    waited = nil
    approver = in_thread { approve_credit.tap { waited = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started } }

    assert_not_nil defeater.value
    entry = approver.value
    assert_kind_of CoinTransaction, entry
    assert_operator waited, :>, 0.5, "the approval's read waited for the defeat to commit"
    assert_equal 0, CoinHold.count, "never a hold behind an ended boss"
    assert_equal 10, Coins::Balance.total(@user)
    perform_enqueued_jobs
    assert_equal 10, Coins::Balance.total(@user), "the release finds nothing to pay twice"
  end

  test "a defeat that has already committed: the approval credits at once" do
    defeat
    entry = approve_credit
    assert_kind_of CoinTransaction, entry
    assert_equal 0, CoinHold.count
  end
end
