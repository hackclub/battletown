require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"

# A withdrawal or a rejection racing the ship that defeats the boss: the two take turns (the boss chain lock), so the same hours never both help to
# defeat a boss and come back to be shipped again. Real threads on real connections; these commit and clean up after themselves.
class Ships::BossDoubleHitConcurrencyTest < ActiveSupport::TestCase
  include BossesHelper
  include CoinsHelper
  include ShipsTestSupport

  self.use_transactional_tests = false

  CODED_ON = Date.new(2026, 11, 8)
  ROUNDS = 6

  setup do
    @users = []
    ActiveRecord::Base.connection_pool.disable_query_cache!
  end

  teardown do
    ActiveRecord::Base.connection_pool.enable_query_cache!
    Bosses::Chain.lock_timeout = nil
    User.where(id: @users.map(&:id)).delete_all
    Boss.delete_all
    BossSetting.delete_all
    BossName.delete_all
    WeekActivity.delete_all
    AnalyticsEvent.where(name: %w[boss_hit boss_defeated boss_spawned ship_submitted ship_withdrawn ship_rejected]).delete_all
  end

  def player(hours)
    user = build_user
    @users << user
    project = make_project(user, name: "Race #{SecureRandom.hex(3)}", hackatime: "race-#{SecureRandom.hex(3)}")
    code(user, CODED_ON, hours * HOUR, hackatime: project.hackatime_links.first.hackatime_project)
    [ user, project ]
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

  # 3 HP at 1 HP an hour. The waiting ship is 1 hour, the other player's ship 2: together they kill, the second alone does not.
  def set_up_round
    boss = make_boss(hp: 3, hp_per_hour_milli: 1000)
    _, waiting_project = player(1)
    waiting = Ships::Submit.call(project: waiting_project, attributes: ship_attrs, submit: true)
    _, closer_project = player(2)
    [ boss, waiting, closer_project ]
  end

  def raw_everywhere = Boss.all.sum { |boss| Bosses::Damage.raw_seconds(boss) }

  def reset_round
    User.where(id: @users.map(&:id)).delete_all
    @users.clear
    Boss.delete_all
    BossSetting.delete_all
  end

  test "withdrawing a ship while another ship defeats the boss: the ship is kept if the boss fell, free if it did not" do
    ROUNDS.times do
      boss, waiting, closer_project = set_up_round
      withdrawal, submission = race(-> { Ships::Withdraw.call(ship: waiting) },
                                    -> { Ships::Submit.call(project: closer_project, attributes: ship_attrs, submit: true) })

      assert_equal :ok, submission.first, submission.inspect
      fell = boss.reload.defeated_at.present?
      if fell
        assert_kind_of Ships::Withdraw::BossDefeated, withdrawal.last, "the boss fell first, so the ship counts for good"
        assert_equal "submitted", waiting.reload.status
        assert_equal 3 * HOUR, raw_everywhere
      else
        assert_equal [ :ok, true ], withdrawal, "the withdrawal came first, so the boss never counted the ship"
        assert_equal "withdrawn", waiting.reload.status
        assert_equal 2 * HOUR, raw_everywhere
      end
      reset_round
    end
  end

  test "rejecting a ship while another ship defeats the boss: its hours are spent exactly when the boss fell" do
    reviewer = users(:onboarded)
    ROUNDS.times do
      boss, waiting, closer_project = set_up_round
      rejection, submission = race(-> { Ships::RequestChanges.call(ship: waiting, reviewer: reviewer, todos: [ "Not yet" ]) },
                                   -> { Ships::Submit.call(project: closer_project, attributes: ship_attrs, submit: true) })

      assert_equal :ok, rejection.first, rejection.inspect
      assert_equal :ok, submission.first, submission.inspect
      waiting.reload
      assert_equal "changes_needed", waiting.status, "a reviewer's decision is never refused"
      assert_equal boss.reload.defeated_at.present?, waiting.hours_spent
      assert_equal 2 * HOUR, raw_everywhere, "a rejected ship deals no damage"
      assert_equal waiting.hours_spent ? 0 : HOUR, Ships::Window.call(waiting.project).seconds
      reset_round
    end
  end
end
