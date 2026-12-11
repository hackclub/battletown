require "test_helper"
require_relative "../../support/shop_helper"
require_relative "../../support/ships_test_support"

# The daily time the chosen prize needs by the end of the program, from the coins still missing (Pace::Needed does the sums).
class Dashboard::PrizePlanTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 12, 10, 12) # 22 days left, today included, to the 31 Dec end of the program

  setup do
    @user = users(:onboarded) # T-shirt, 50 coins at 10 coins an hour: 5 hours
    @user.update_columns(pace_minutes: 60)
  end

  # `coded_today` stands in for the unshipped time on the project, all of it coded today (so it is also in today's total).
  def plan(bonus_bps: 0, now: NOW, coded_today: 0, window: coded_today, window_today: [ coded_today, window ].min)
    presenter = Dashboard::Presenter.new(user: @user.reload, now: now)
    presenter.define_singleton_method(:active_bonus_bps) { bonus_bps }
    presenter.define_singleton_method(:project) { Struct.new(:window_seconds, :first_ship, :window_today_seconds).new(window, false, window_today) }
    presenter.define_singleton_method(:today) { Struct.new(:seconds).new(coded_today) }
    presenter.prize_plan
  end

  test "no prize and a free one have no plan" do
    @user.update_columns(prize_key: nil)
    assert_nil plan
    @user.update_columns(prize_key: "signup_sticker")
    assert_nil plan
  end

  test "the coins missing become time at today's rate: 50 coins is 5 hours, and a bonus shortens it" do
    result = plan
    assert_equal 5 * 3600, result.seconds_to_go
    assert_equal 5, result.hours_to_go
    assert_equal [ :on_chosen, 60 ], [ result.needed.state, result.needed.minutes ]
    assert_equal Date.new(2026, 12, 14), result.eta_date, "five days at an hour a day, today as day one"

    bonus = plan(bonus_bps: 1000) # 11 coins an hour: 4 h 33 min
    assert_equal 4 * 3600 + 33 * 60, bonus.seconds_to_go
    assert_equal 5, bonus.hours_to_go, "whole hours, rounded up"
  end

  test "coins in the balance and unshipped time both count" do
    give_coins(@user, 20)
    assert_equal 3 * 3600, plan.seconds_to_go
    assert_equal 2 * 3600, plan(window: 3600).seconds_to_go, "an hour coded and not yet shipped is 10 coins on its way"
  end

  test "enough coins is reached: nothing needed, no date, the whole grid on offer" do
    give_coins(@user, 50)
    result = plan
    assert result.reached?
    assert_nil result.needed.minutes
    assert_nil result.eta_date
    assert_equal User::PACES, result.paces
    assert_empty result.options
    assert_nil result.chart
  end

  test "enough unshipped time is reached too" do
    assert plan(window: 5 * 3600).reached?
  end

  test "today's coding is added back so the need does not shrink while they code" do
    @user.update_columns(pace_minutes: 15)
    now = Time.utc(2026, 12, 25, 12) # 7 days left: 5 hours needs 45 a day
    start = plan(now: now)
    coded = plan(now: now, coded_today: 2400)
    assert_equal 5 * 3600 - 2520, coded.seconds_to_go, "the time to go does shrink (40 minutes is 7 whole coins: 42 minutes)"
    assert_equal 5 * 3600 - 120, coded.plan_seconds, "what is added back is the time actually coded, so the sum is within a coin of the start"
    assert_equal [ :raised, 45 ], [ coded.needed.state, coded.needed.minutes ]
    assert_equal start.eta_date, coded.eta_date
    assert_equal start.options.map(&:eta_date), coded.options.map(&:eta_date)
  end

  test "today's time that is not in the unshipped window is not added back: a ship sent today, or another project, never moves the need" do
    @user.update_columns(pace_minutes: 15)
    now = Time.utc(2026, 12, 25, 12)
    sent = plan(now: now, coded_today: 2 * 3600, window: 0) # two hours coded today and already on a ship that is waiting: the window is empty
    assert_equal sent.seconds_to_go, sent.plan_seconds
    elsewhere = plan(now: now, coded_today: 2 * 3600, window: 0, window_today: 0) # the same two hours on a project that is not the active one
    assert_equal elsewhere.seconds_to_go, elsewhere.plan_seconds
    older = plan(now: now, coded_today: 3600, window: 2 * 3600, window_today: 0) # the window is yesterday's time; today's hour is elsewhere
    assert_equal older.seconds_to_go, older.plan_seconds
  end

  test "what was added back never goes past the price" do
    result = plan(coded_today: 9 * 3600, window: 3600) # a day of coding that is mostly not on this prize's window
    assert_equal 4 * 3600, result.seconds_to_go
    assert_equal 5 * 3600, result.plan_seconds
  end

  test "a pace that is too slow is raised, and the plan says which paces work" do
    @user.update_columns(pace_minutes: 15)
    now = Time.utc(2026, 12, 25, 12) # 7 days left
    result = plan(now: now)
    assert_equal [ 45, 60, 90, 120, 180, 240, 300 ], result.paces
    assert_not result.reaches?(30)
    assert result.reaches?(45)
    assert_equal Date.new(2026, 12, 31), result.eta(45), "seven days at 45 minutes: exactly the last day"
    assert_equal Date.new(2027, 1, 3), result.eta(30)
    assert_equal [ 30, 45, 60, 90, 120, 180, 240, 300 ].last(8), result.options.map(&:minutes).last(8)
    assert_equal [ 15 ], result.options.select(&:chosen).map(&:minutes)
    assert_equal [ 45 ], result.options.select(&:effective).map(&:minutes)
    assert_equal [ 15, 30, 45 ], result.options.map(&:minutes).first(3)
  end

  test "the calendar's cards: the player's pace, the lowest that gets it, and one too slow" do
    now = Time.utc(2026, 12, 25, 12) # 7 days left: 5 hours needs 45 a day
    result = plan(now: now)
    assert_equal [ 30, 45, 60 ], result.cards.map(&:minutes)
    assert_equal [ false, true, true ], result.cards.map(&:reaches)
    assert_equal [ 60 ], result.cards.select(&:chosen).map(&:minutes)
    assert_equal [ 60 ], result.cards.select(&:effective).map(&:minutes)

    @user.update_columns(pace_minutes: 15) # too slow: it is the one that does not make it, then the lowest that does
    assert_equal [ 15, 45 ], plan(now: now).cards.map(&:minutes)

    @user.update_columns(pace_minutes: 45) # the lowest itself: it, and the one just under it
    assert_equal [ 30, 45 ], plan(now: now).cards.map(&:minutes)

    @user.update_columns(pace_minutes: 60) # plenty of time: nothing is too slow
    assert_equal [ 15, 60 ], plan.cards.map(&:minutes)
  end

  test "no card when nothing is left to earn" do
    give_coins(@user, 50)
    assert_empty plan.cards
  end

  test "with nothing that makes it the cards are theirs and the biggest pace" do
    assert_equal [ 60, 300 ], plan(now: Time.utc(2027, 1, 2, 12)).cards.map(&:minutes)
  end

  test "after the program ends nothing reaches, and a stand-in length is used with no end date" do
    over = plan(now: Time.utc(2027, 1, 2, 12))
    assert_equal :out_of_reach, over.needed.state
    assert_empty over.paces
    assert_nil over.chart

    original = Onboarding::DailyTime.method(:ends_on)
    Onboarding::DailyTime.define_singleton_method(:ends_on) { nil }
    begin
      standing = plan(now: Time.utc(2027, 1, 2, 12))
      assert_equal 30, standing.needed.days_left, "the stand-in length, from today"
      assert_equal :on_chosen, standing.needed.state
    ensure
      Onboarding::DailyTime.define_singleton_method(:ends_on, original)
    end
  end

  test "the chart: a start, the price, the days to the end and a line for each option" do
    give_coins(@user, 20)
    chart = plan.chart
    assert_equal [ 50, 21 ], [ chart.price_coins, chart.days_to_end ]
    assert_equal 20, chart.start_coins, "the coins at the start of the day"
    assert_equal plan.options.map(&:minutes), chart.lines.map(&:minutes)
    line = chart.lines.find { |entry| entry.minutes == 60 }
    assert_equal 10, line.slope_per_day, "an hour a day at 10 coins an hour"
    assert_equal [ 2, Date.new(2026, 12, 12), true ], [ line.stop_day, line.eta_date, line.reaches ]
    assert_equal 5, plan(bonus_bps: 1000).chart.lines.find { |entry| entry.minutes == 30 }.slope_per_day.floor, "30 minutes at 11 an hour: 5.5 a day"
  end

  test "the start of the chart does not move while they code" do
    give_coins(@user, 20)
    assert_equal plan.chart.start_coins, plan(coded_today: 1800).chart.start_coins
  end
end
