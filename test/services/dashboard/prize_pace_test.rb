require "test_helper"
require_relative "../../support/shop_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/ships_test_support"

# "Am I on track for my prize?": coins still missing, turned into coding time at today's bonus, judged against the pledged pace.
class Dashboard::PrizePaceTest < ActiveSupport::TestCase
  include ShopTestHelper
  include BossesHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 11, 20, 12) # a Friday; the user's zone is UTC

  setup do
    @user = users(:onboarded) # T-shirt, 50 coins, signed up 1 Jan
    @user.update_columns(coding_days: 0b0011111, pace_minutes: 60) # monday to friday, an hour a day: 300 minutes a week
    @today = Date.new(2026, 11, 20)
  end

  def pace(bonus_bps: 0, now: NOW)
    presenter = Dashboard::Presenter.new(user: @user.reload, now: now)
    presenter.define_singleton_method(:active_bonus_bps) { bonus_bps }
    presenter.prize_pace
  end

  # A presenter at `now` with `seconds` coded today on the active project (counted in the window and in today's total).
  def presenter_at(now, seconds)
    presenter = Dashboard::Presenter.new(user: @user.reload, now: now)
    presenter.define_singleton_method(:active_bonus_bps) { 0 }
    presenter.define_singleton_method(:project) { Struct.new(:window_seconds, :first_ship, :window_today_seconds).new(seconds, false, seconds) }
    presenter.define_singleton_method(:today) { Struct.new(:seconds).new(seconds) }
    presenter
  end

  test "no prize, or a free one, means no check" do
    @user.update_columns(prize_key: nil)
    assert_nil pace
    @user.update_columns(prize_key: "signup_sticker")
    assert_nil pace
  end

  test "the coins missing become coding time at the base rate: 50 coins is 5 hours" do
    assert_equal "About 5 hours of coding to go", pace.to_go
    assert_nil pace.bonus
  end

  test "an active bonus shortens the time left, and says so" do
    result = pace(bonus_bps: 1000) # 10%: 11 coins an hour
    assert_equal "About 4 hours 33 minutes of coding to go", result.to_go
    assert_equal "with your 10% bonus", result.bonus
    assert_equal 1000, result.bonus_percent
  end

  test "coins already in the balance count, and so does time coded on the project since its last ship" do
    give_coins(@user, 20)
    assert_equal "About 3 hours of coding to go", pace.to_go

    project = make_project(@user)
    code(@user, @today - 1, 3600)
    assert_equal "About 2 hours of coding to go", pace.to_go, "an hour coded and not yet shipped is 10 coins on its way"
  end

  test "enough coins, or enough coded time that shipping will do it, is reached" do
    give_coins(@user, 50)
    assert_equal :reached, pace.state
    assert_equal "Enough for it", pace.badge
    assert_match(/Spend them in the armoury/, pace.to_go)
    assert_nil pace.plan

    other = users(:new_user)
    other.update_columns(prize_key: "tshirt", signed_up_on: Date.new(2026, 1, 1), created_at: Time.utc(2026, 1, 1))
    @user = other
    make_project(other)
    code(other, @today - 1, 5 * 3600)
    assert_equal :reached, pace.state
    assert_match(/Ship your time/, pace.to_go)
  end

  test "the first counted day has no verdict yet" do
    @user.update_columns(created_at: Time.utc(2026, 11, 20, 8), signed_up_on: @today)
    assert_equal :starting, pace.state
    assert_nil pace.badge, "no badge for someone just starting"
  end

  test "on track when the recent days add up to the needed time for those days, behind when they do not" do
    @user.update_columns(created_at: Time.utc(2026, 11, 1), signed_up_on: Date.new(2026, 11, 1))
    assert_equal :behind, pace.state, "nothing coded this week against 420 needed minutes"

    (0..6).each { |back| add_hours(@user, @today - back, 3000) } # 7 x 50 = 350 minutes: under 420
    assert_equal :behind, pace.state

    add_hours(@user, @today, 4200) # 7 x 50 + 70 = 420 minutes in all (the week is judged on 60 a day)
    assert_equal :on_track, pace.state
    assert_equal "On track", pace.badge
  end

  test "a person in their second day is judged on the days they have had" do
    @user.update_columns(created_at: Time.utc(2026, 11, 19, 8), signed_up_on: Date.new(2026, 11, 19))
    assert_equal :behind, pace.state, "two days in, no coding: 120 minutes needed for two days"
    add_hours(@user, @today - 1, 7200)
    assert_equal :on_track, pace.state
  end

  test "a pace that is too slow is judged on the pace the prize needs, not the one they chose" do
    @user.update_columns(created_at: Time.utc(2026, 11, 1), signed_up_on: Date.new(2026, 11, 1), pace_minutes: 15)
    (0..6).each { |back| add_hours(@user, @today - back, 900) } # 15 minutes a day: what they chose, and plenty for 5 hours by 31 Dec
    assert_equal :on_track, pace.state, "15 a day gets 5 hours done in 20 of the 42 days left"

    prize = Prize.paid.max_by { |item| item.hours.to_f }
    @user.update_columns(prize_key: prize.key)
    result = pace
    assert_equal :behind, result.state, "the dear prize needs far more than 15 a day, and the week is judged on that"
    assert_match(/\A15 minutes a day won't make it by December 31\./, result.late_text)
  end

  test "the plan says where the needed pace lands: the pace they chose when it gets the prize there" do
    # 5 hours to go at 60 a day, every day counting, today as day one: five days
    assert_equal "At 60 minutes a day, around 24 Nov", pace.plan
    assert_equal "November 24", pace.date_text
    assert_nil pace.late_text

    @user.update_columns(pace_minutes: 15) # 20 days: still in time
    assert_equal "At 15 minutes a day, around 9 Dec", pace.plan

    @user.update_columns(coding_days: 0, pace_minutes: nil) # no pace picked: the default hour
    assert_equal "At 60 minutes a day, around 24 Nov", pace.plan
  end

  test "a pace too slow for the end of the program is raised to the lowest that works, and says so" do
    travel_to(Time.utc(2026, 12, 20, 12)) do
      @user.update_columns(pace_minutes: 15) # 5 hours is 20 days at 15 a day: 12 days left
      result = pace(now: Time.utc(2026, 12, 20, 12))
      assert_equal "At 30 minutes a day, around 29 Dec", result.plan, "10 days at 30 a day fits in the 12 left"
      assert_nil result.date_text
      assert_equal "15 minutes a day won't make it by December 31. 30 minutes a day would.", result.late_text
    end
  end

  test "the need does not shrink while they code: today's time is added back to what is left" do
    @user.update_columns(pace_minutes: 15)
    now = Time.utc(2026, 12, 25, 12) # 7 days left, today included: 5 hours needs 45 a day
    plan = ->(coded) { Dashboard::PrizePlan.for(presenter_at(now, coded)) }
    start = plan.call(0)
    assert_equal [ :raised, 45 ], [ start.needed.state, start.needed.minutes ]

    coded = plan.call(2400) # 40 minutes of coding today: 4h20 left, plus the 40 back
    assert_equal 45, coded.needed.minutes
    assert_equal start.needed.eta_date, coded.needed.eta_date
  end

  test "the deflation, crew and quest bonuses are not guessed at: the rate is only the base plus the one active bonus" do
    assert_equal "About 5 hours of coding to go", pace(bonus_bps: 0).to_go
    assert_equal "About 4 hours 10 minutes of coding to go", pace(bonus_bps: 2000).to_go, "20%: 12 coins an hour"
  end

  # The coins counted for time coded since the last ship must be what approving that time would pay: the same whole
  # coins, by the same rounding (Coins::ShipPayout), for the time on one day at today's bonus, under the start of the gradient (5 hours).
  test "time coded and not yet shipped counts as the whole coins the ship payout would pay for it" do
    unshipped = lambda do |seconds, bps|
      presenter = Dashboard::Presenter.new(user: @user, now: NOW)
      presenter.define_singleton_method(:active_bonus_bps) { bps }
      presenter.define_singleton_method(:project) { Struct.new(:window_seconds, :first_ship, :window_today_seconds).new(seconds, false, seconds) }
      Dashboard::PrizePace.new(presenter).send(:coded_unshipped_coins)
    end
    paid = lambda do |seconds, bps|
      Coins::ShipPayout.call(approved_seconds: seconds, coded_seconds_by_date: { @today => seconds }, bonus_bps_by_date: { @today => bps }).total_coins
    end

    assert_equal 21, unshipped.call(7200, 670), "2 hours at 6.7%: 20 + a 1.34 bonus, rounded down"
    assert_equal 16, unshipped.call(5400, 1000), "1h30 at 10%: 15 + 1.5, rounded down"
    assert_equal 10, unshipped.call(3600, 500), "1 hour at 5%: 10 + a half-coin bonus, rounded down"
    assert_equal 8, unshipped.call(2700, 500), "45 minutes: the base 7.5 rounds up to 8"
    assert_equal 0, unshipped.call(0, 670)

    random = Random.new(11)
    300.times do
      seconds = random.rand(0..Game::Config.current.deflation_full_for(false) + 3600) # across the whole gradient
      bps = [ 0, 400, 500, 580, 670, 750, 1500, random.rand(0..10_000) ].sample(random: random)
      assert_equal paid.call(seconds, bps), unshipped.call(seconds, bps), "#{seconds} s at #{bps} bps"
    end
  end
end
