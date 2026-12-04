require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/bosses_helper"

# The streak multiplier chip on the coin tag (Presenter#streak_multiplier): 1 + the bonus a day reaching the 15-minute mark today earns
# (Presenter#active_bonus_bps: Game::BonusRamp for that streak day, with the welcome-back floor), two decimals, only while a streak runs.
class Dashboard::StreakMultiplierTest < ActiveSupport::TestCase
  include CoinsHelper
  include BossesHelper

  # A Saturday, midday UTC: the 14th is "today" for a UTC user.
  NOW = Time.utc(2026, 11, 14, 12)
  TODAY = Date.new(2026, 11, 14)

  setup do
    @user = build_user(created_on: TODAY - 30)
  end

  def multiplier(now: NOW)
    Game::Settle.call(@user, through: now)
    Dashboard::Presenter.new(user: @user, now: now).streak_multiplier
  end

  def code(dates, seconds: 900) = Array(dates).each { |date| add_hours(@user, date, seconds) }

  def with_ramp(bps)
    original = Game::Config.current
    Game::Config.instance_variable_set(:@current, original.with(ramp_bps: bps.freeze))
    yield
  ensure
    Game::Config.instance_variable_set(:@current, original)
  end

  test "no streak: no chip, not even today's minutes short of the mark" do
    assert_nil multiplier
    code(TODAY, seconds: 899)
    assert_nil multiplier
  end

  test "day one, once today reaches the mark: the first value of the ramp" do
    code(TODAY)
    assert_equal "1.05×", multiplier
  end

  test "mid-streak: the day today makes, before and after today reaches the mark" do
    code((TODAY - 3)..(TODAY - 1))
    assert_equal "1.09×", multiplier, "day 4 of the ramp is 9.2%, before today's 15 minutes"
    code(TODAY)
    assert_equal "1.09×", multiplier, "and the same once today counts"
  end

  test "the top of the ramp" do
    code((TODAY - 20)..TODAY)
    assert_equal "1.20×", multiplier
  end

  test "held only by the freeze (the last day was frozen and earned nothing): no chip until today reaches the mark" do
    code((TODAY - 4)..(TODAY - 2))
    assert_nil multiplier
    assert DailyResult.find_by!(user_id: @user.id, local_date: TODAY - 1).freeze_used
    code(TODAY)
    assert_equal "1.09×", multiplier
  end

  test "a broken streak shows nothing" do
    code((TODAY - 5)..(TODAY - 3)) # the 12th used the freeze, the 13th ended it
    assert_nil multiplier
  end

  test "every number comes from the ramp in config, rounded half up to two decimals" do
    code(TODAY)
    with_ramp([ 1050, 2000 ]) { assert_equal "1.11×", multiplier } # 10.5% is 1.105
    with_ramp([ 250 ]) { assert_equal "1.03×", multiplier }        # 2.5% is 1.025
    with_ramp([ 0 ]) { assert_nil multiplier }
  end

  test "the welcome-back floor raises it, as the payout would" do
    code(TODAY - 10)
    code(TODAY)
    with_feature(:returning) do
      assert_equal "1.10×", multiplier # day one is 5%; the floor makes it 10.3%
      assert_equal 1030, Dashboard::Presenter.new(user: @user, now: NOW).active_bonus_bps
    end
  end
end
