require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/ships_test_support"

# The Monday-first days of the strip and the calendar (Dashboard::Calendar): states, goal-met against each day's own goal, one query whatever the number of days.
class Dashboard::CalendarTest < ActiveSupport::TestCase
  include BossesHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 12, 10, 12) # Thursday; the program ends on 31 Dec
  TODAY = Date.new(2026, 12, 10)

  setup do
    @user = users(:onboarded)
    @user.update_columns(pace_minutes: 60, prize_key: "tshirt", signed_up_on: TODAY - 30, created_at: (TODAY - 30).in_time_zone("UTC"))
    Flipper.enable(:dashboard_v2)
  end

  def calendar = Dashboard::Presenter.new(user: @user.reload, now: NOW).calendar

  def cells(weeks) = weeks.flat_map(&:days).index_by(&:date)

  test "off, the presenter has no calendar and no strip" do
    Flipper.disable(:dashboard_v2)
    presenter = Dashboard::Presenter.new(user: @user, now: NOW)
    assert_nil presenter.calendar
    assert_nil presenter.week_strip
  end

  test "weeks run Monday to Sunday from this week through the week the program ends" do
    weeks = calendar.weeks # 5 hours at an hour a day lands on Mon 14 Dec; the program ends Thu 31 Dec
    assert_equal [ Date.new(2026, 12, 7), Date.new(2026, 12, 14), Date.new(2026, 12, 21), Date.new(2026, 12, 28) ], weeks.map(&:start_date)
    assert_equal [ Date.new(2026, 12, 13), Date.new(2026, 12, 20), Date.new(2026, 12, 27), Date.new(2027, 1, 3) ], weeks.map(&:end_date)
    assert_equal [ "This week", "Next week" ], weeks.first(2).map(&:label)
    assert_equal [ "Dec 7–13", "Dec 14–20", "Dec 21–27", "Dec 28 – Jan 3" ], weeks.map(&:range_text)
    assert(weeks.all? { |week| week.days.size == 7 && week.days.first.date.monday? })
  end

  test "a week across a month shows both months" do
    @user.update_columns(prize_key: "mechanical_keyboard", pace_minutes: 15) # 30 hours in 22 days is 90 minutes a day: lands on 30 Dec
    weeks = calendar.weeks
    assert_equal Date.new(2026, 12, 28), weeks.last.start_date
    assert_equal "Dec 28 – Jan 3", weeks.last.range_text
  end

  test "states: past, today, future, the prize day, after it and off the program" do
    cells = cells(calendar.weeks)
    assert_equal :past, cells[Date.new(2026, 12, 9)].state
    assert_equal :today, cells[TODAY].state
    assert_predicate cells[TODAY], :today
    assert_equal :future, cells[Date.new(2026, 12, 13)].state
    assert_equal :prize_day, cells[Date.new(2026, 12, 14)].state
    assert_equal :after, cells[Date.new(2026, 12, 15)].state
    assert_equal 60, cells[Date.new(2026, 12, 13)].needed_minutes
    assert_equal "1h", cells[Date.new(2026, 12, 13)].minutes_text
  end

  test "days after the program's last day are off the program, the ones between the prize day and it are after" do
    @user.update_columns(prize_key: "mechanical_keyboard", pace_minutes: 300) # 30 hours: six days at 5 hours, lands 15 Dec
    cells = cells(Dashboard::Presenter.new(user: @user.reload, now: Time.utc(2026, 12, 28, 12)).calendar.weeks)
    assert_equal :off_program, cells.fetch(cells.keys.find { |date| date > Date.new(2026, 12, 31) }).state
    assert_equal :future, cells[Date.new(2026, 12, 29)].state
  end

  test "days before the first counted day are blank" do
    @user.update_columns(signed_up_on: TODAY - 2)
    cells = cells(calendar.weeks)
    assert_not cells[Date.new(2026, 12, 7)].counted
    assert_nil cells[Date.new(2026, 12, 7)].minutes_text
    assert_not cells[Date.new(2026, 12, 7)].goal_met
    assert cells[Date.new(2026, 12, 8)].counted
  end

  test "worked time and goal-met come from the ledger against the day's own goal" do
    add_hours(@user, Date.new(2026, 12, 7), 31 * 60)
    add_hours(@user, Date.new(2026, 12, 8), 64 * 60)
    cells = cells(calendar.weeks)
    assert_equal "31m", cells[Date.new(2026, 12, 7)].minutes_text
    assert_not cells[Date.new(2026, 12, 7)].goal_met
    assert_equal "1h 4m", cells[Date.new(2026, 12, 8)].minutes_text
    assert cells[Date.new(2026, 12, 8)].goal_met
    assert_equal "0m", cells[Date.new(2026, 12, 9)].minutes_text
  end

  test "a settled day is judged by the goal it settled with, an old row by the game's goal, an unsettled closed day by the pace" do
    day = Date.new(2026, 12, 8)
    add_hours(@user, day, 40 * 60)
    add_hours(@user, Date.new(2026, 12, 9), 40 * 60)
    add_hours(@user, Date.new(2026, 12, 7), 40 * 60)
    DailyResult.create!(user: @user, local_date: day, raw_seconds: 40 * 60, quick_met: true, goal_met: false, streak_15: 1, goal_streak: 0, days_since_freeze: 0,
                        bonus_bps: 0, freeze_used: false, freeze_available: true, personal_goal_minutes: 30, personal_goal_streak: 1)
    DailyResult.create!(user: @user, local_date: Date.new(2026, 12, 7), raw_seconds: 40 * 60, quick_met: true, goal_met: false, streak_15: 1, goal_streak: 0, days_since_freeze: 0,
                        bonus_bps: 0, freeze_used: false, freeze_available: true)
    cells = cells(calendar.weeks)
    assert cells[day].goal_met, "settled with a 30 minute goal"
    assert_equal 30, cells[day].needed_minutes
    assert_not cells[Date.new(2026, 12, 7)].goal_met, "no personal goal stored: the game's 60 minutes"
    assert_not cells[Date.new(2026, 12, 9)].goal_met, "not settled: their pace, 60 minutes"
    assert cells[day].quick_met
  end

  test "today's goal-met is against their own goal, with what the prize needs beside it, and its streak flag is the presenter's" do
    add_hours(@user, TODAY, 61 * 60)
    today = cells(calendar.weeks)[TODAY]
    assert today.goal_met
    assert_equal 60, today.needed_minutes
  end

  test "when the prize needs more than their goal, today still turns green at their goal, as it will once it closes" do
    now = Time.utc(2026, 12, 29, 12) # three days left: five hours needs well over an hour a day
    add_hours(@user, Date.new(2026, 12, 29), 65 * 60)
    today = cells(Dashboard::Presenter.new(user: @user.reload, now: now).calendar.weeks)[Date.new(2026, 12, 29)]
    assert_operator today.needed_minutes, :>, 60
    assert today.goal_met, "65 minutes against their own 60"
  end

  test "the strip has no cells after the program's last day" do
    @user.update_columns(prize_key: nil)
    now = Time.utc(2026, 12, 30, 12)
    strip = Dashboard::Presenter.new(user: @user.reload, now: now).week_strip
    assert_equal Date.new(2026, 12, 31), strip.days.last.date
    assert_not_includes strip.days.map(&:state), :off_program
    assert_equal Date.new(2026, 12, 27), strip.days.first.date
  end

  test "the strip is three days back, today, three ahead and then the prize cell" do
    strip = calendar.strip
    assert_equal (Date.new(2026, 12, 7)..Date.new(2026, 12, 13)).to_a, strip.days.map(&:date)
    assert_equal :prize_day, strip.prize.state
    assert_equal Date.new(2026, 12, 14), strip.prize.date
  end

  test "the strip stops before the prize day, and has no prize cell with no prize" do
    @user.update_columns(prize_key: "mechanical_keyboard", pace_minutes: 30)
    presenter = Dashboard::Presenter.new(user: @user.reload, now: NOW)
    assert_equal 7, presenter.week_strip.days.size
    @user.update_columns(prize_key: nil)
    bare = Dashboard::Presenter.new(user: @user.reload, now: NOW)
    assert_nil bare.week_strip.prize
    assert_equal 30, bare.calendar.weeks.first.days.last.needed_minutes, "their own goal"
  end

  test "a prize that lands after the program's last day has no cell, and the calendar stops with the program" do
    @user.update_columns(prize_key: "headphones", pace_minutes: 60) # 50 hours in two days is out of reach even at 5 hours a day
    calendar = Dashboard::Presenter.new(user: @user.reload, now: Time.utc(2026, 12, 30, 12)).calendar
    assert_nil calendar.prize_date
    assert_nil calendar.strip.prize
    assert_equal [ Date.new(2026, 12, 28) ], calendar.weeks.map(&:start_date)
    assert_equal :off_program, cells(calendar.weeks)[Date.new(2027, 1, 1)].state
  end

  test "one query however many days: the ledger and the settled days read together" do
    presenter = Dashboard::Presenter.new(user: @user.reload, now: NOW)
    presenter.prize_plan
    presenter.today
    (1..9).each { |back| add_hours(@user, TODAY - back, 1800) }
    queries = []
    counter = ->(*, payload) { queries << payload[:sql] unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      calendar = presenter.calendar
      calendar.weeks
      calendar.strip
    end
    assert_equal 1, queries.size, queries.inspect
  end
end
