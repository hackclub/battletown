require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"

# Two releases of the same hold at the same moment, on real connections, credit once. These commit (no wrapping transaction) and clean up after themselves.
class Coins::HoldConcurrencyTest < ActiveSupport::TestCase
  include BossesHelper
  include CoinsHelper
  include ShipsTestSupport

  self.use_transactional_tests = false

  setup do
    ActiveRecord::Base.connection_pool.disable_query_cache!
    @user = build_user
    @boss = make_boss(spawned_at: Time.utc(2026, 11, 1))
    project = make_project(@user, name: "Race", hackatime: "race")
    @ship = Ship.create!(user: @user, project: project, status: "approved", description: "d", repo_url: REPO, coded_seconds: HOUR, approved_seconds: HOUR, boss_id: @boss.id,
                         window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => HOUR },
                         submitted_at: Time.utc(2026, 11, 10, 12), reviewed_at: Time.utc(2026, 11, 11, 12))
    [ [ "ship_approval", 10 ], [ "streak_bonus", 2 ] ].each do |kind, amount|
      CoinHold.create!(user: @user, ship: @ship, boss: @boss, kind: kind, amount: amount, idempotency_key: "#{kind}:Ship:#{@ship.id}", reference_type: "Ship", reference_id: @ship.id, created_by: "ship_approval")
    end
    @boss.update_columns(ended_at: Time.utc(2026, 11, 20, 12))
  end

  teardown do
    ActiveRecord::Base.connection_pool.enable_query_cache!
    User.where(id: @user.id).delete_all
    Ship.where.not(boss_id: nil).update_all(boss_id: nil)
    Boss.delete_all
  end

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
        ActiveRecord::Base.connection_pool.release_connection
      end
    end
    blocks.size.times { Timeout.timeout(30) { ready.pop } }
    blocks.size.times { gate << true }
    threads.map(&:value)
  end

  test "three releases at the same moment credit each hold exactly once" do
    outcomes = race(-> { Coins::Hold.release_boss(@boss) }, -> { Coins::Hold.release_boss(@boss) }, -> { Coins::Hold.reconcile })

    assert outcomes.all? { |kind, _| kind == :ok }, outcomes.select { |kind, _| kind == :error }.map { |_, error| "#{error.class}: #{error.message}" }.inspect
    assert_equal 2, outcomes.sum { |_, count| count }, "the holds were released by one of them, once"
    assert_equal [ 2 ], [ CoinTransaction.where(user_id: @user.id).count ]
    assert_equal 12, Coins::Balance.total(@user)
    assert_equal 0, CoinHold.waiting.count
  end
end
