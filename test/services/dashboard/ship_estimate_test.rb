require "test_helper"
require_relative "../../support/ships_test_support"

# The coins the unshipped time turns into once approved (Dashboard::ShipEstimate), shared by the prize plan and the ship pop-up.
class Dashboard::ShipEstimateTest < ActiveSupport::TestCase
  include ShipsTestSupport

  test "16500 seconds at 10 coins an hour with a 7 percent bonus is about 49 coins, and no time is no coins" do
    assert_equal 49, Dashboard::ShipEstimate.for_seconds(16_500, first_ship: false, bonus_bps: 700)
    assert_equal 46, Dashboard::ShipEstimate.for_seconds(16_500, first_ship: false, bonus_bps: 0)
    assert_equal 0, Dashboard::ShipEstimate.for_seconds(0, first_ship: false, bonus_bps: 700)
  end

  test "a first ship deflates later than a normal one, so it earns at least as much for a long window" do
    long = 8 * 3600
    assert_operator Dashboard::ShipEstimate.for_seconds(long, first_ship: true, bonus_bps: 0), :>=, Dashboard::ShipEstimate.for_seconds(long, first_ship: false, bonus_bps: 0)
  end

  test "from a presenter it reads the project's window and today's bonus, and the prize plan's progress is the same number" do
    user = users(:onboarded)
    user.update_columns(prize_key: "tshirt", signed_up_on: Date.new(2026, 11, 1))
    make_project(user)
    code(user, Date.new(2026, 11, 14), 2 * 3600)
    presenter = Dashboard::Presenter.new(user: user.reload, now: Time.utc(2026, 11, 14, 12))
    coins = Dashboard::ShipEstimate.coins(presenter)
    assert_equal Dashboard::ShipEstimate.for_seconds(2 * 3600, first_ship: true, bonus_bps: presenter.active_bonus_bps), coins
    assert_equal coins, Dashboard::PrizePlan.coded_unshipped_coins(presenter)
    assert_operator coins, :>=, 20
  end

  test "with no project there is nothing to estimate" do
    user = users(:onboarded)
    user.projects.destroy_all
    assert_equal 0, Dashboard::ShipEstimate.coins(Dashboard::Presenter.new(user: user, now: Time.utc(2026, 11, 14, 12)))
  end
end
