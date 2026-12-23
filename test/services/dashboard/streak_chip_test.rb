require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/bosses_helper"

# The chip that opens the streak pop-up (Dashboard::StreakChip): multiplier, days and the next multiplier, read from the presenter's own numbers.
class Dashboard::StreakChipTest < ActiveSupport::TestCase
  include CoinsHelper
  include BossesHelper

  NOW = Time.utc(2026, 11, 14, 12)
  TODAY = Date.new(2026, 11, 14)

  setup do
    @user = build_user(created_on: TODAY - 30)
    Flipper.enable(:dashboard_v2)
  end

  def chip
    Game::Settle.call(@user, through: NOW)
    Dashboard::Presenter.new(user: @user, now: NOW).streak_chip
  end

  test "off, there is no chip" do
    Flipper.disable(:dashboard_v2)
    assert_nil Dashboard::Presenter.new(user: @user, now: NOW).streak_chip
  end

  test "no streak: no multiplier, the card's own words" do
    result = chip
    assert_equal :empty, result.state
    assert_nil result.multiplier_text
    assert_nil result.next_multiplier_text
    assert_equal 0, result.days
    assert_equal "No streak yet", result.note
  end

  test "a running streak shows today's multiplier, the day count and the next multiplier" do
    (TODAY - 3..TODAY).each { |date| add_hours(@user, date, 900) }
    presenter = Dashboard::Presenter.new(user: @user, now: NOW)
    result = chip
    expected = format("×%.2f", Rational(10_000 + presenter.active_bonus_bps, 10_000).round(2))
    assert_equal expected, result.multiplier_text
    assert_equal 4, result.days
    assert_equal "4 days", result.days_text
    assert_equal :active, result.state
    ramp = presenter.projected_streak_bps(presenter.streak_snapshot.carried_quick + 2, TODAY + 1)
    assert_equal format("×%.2f", Rational(10_000 + ramp, 10_000).round(2)), result.next_multiplier_text
    assert_equal "4 days · next #{result.next_multiplier_text}", result.note
    assert_operator result.next_multiplier_text, :>=, result.multiplier_text
  end
end
