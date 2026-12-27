require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"

# Real threads on real connections: the approval handler, the scan and repeated calls all at once credit the milestone exactly once.
class YswsImport::MilestoneConcurrencyTest < ActiveSupport::TestCase
  include CoinsHelper
  include ShipsTestSupport

  self.use_transactional_tests = false

  NOW = Time.utc(2026, 11, 10, 12)

  setup { Flipper.enable(:terra_path); Flipper.enable(:terra_bonus) }

  teardown do
    YswsParticipant.where(email_digest: YswsParticipant.digest("race@example.com")).delete_all
    User.where(id: @user&.id).delete_all
  end

  def race(*blocks)
    gate = Queue.new
    ready = Queue.new
    threads = blocks.map do |block|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          gate.pop
          [ :ok, block.call ]
        rescue StandardError => error
          [ :error, error ]
        end
      end
    end
    blocks.size.times { ready.pop }
    blocks.size.times { gate << true }
    threads.map(&:value)
  end

  test "the pay call, the scan and the approval event racing credit once" do
    @user = build_user(created_on: Date.new(2026, 11, 1))
    @user.update_columns(email: "Race@Example.com")
    project = make_project(@user)
    (1..3).each { |day| code(@user, Date.new(2026, 11, day), 4 * HOUR) }
    ship = submit_ship(project)
    Flipper.disable(:terra_bonus)
    Ships::Approve.call(ship: ship, reviewer: users(:onboarded), approved_seconds: ship.coded_seconds, reduction_reason: "Fewer hours", now: NOW)
    YswsParticipant.create!(ysws: "terra", email_digest: YswsParticipant.digest("race@example.com"))
    Flipper.enable(:terra_bonus)

    pay = -> { YswsImport::Milestone::Pay.call(User.find(@user.id)) }
    outcomes = race(pay, pay, -> { YswsImport::Milestone::PayPending.scan }, -> { YswsImport::Milestone::Triggers.ship_approved(ship_id: ship.id) }, pay)

    assert(outcomes.all? { |kind, _| kind == :ok }, outcomes.map(&:last).inspect)
    assert_equal 1, CoinTransaction.where(user_id: @user.id, kind: "ysws_milestone").count
  end
end
