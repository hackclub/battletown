require "test_helper"

# The event calendar: Friday to Thursday weeks from config/game.yml weeks.starts_on (Friday 13 November 2026 is week 1).
class GameWeeksTest < ActiveSupport::TestCase
  Weeks = Game::Weeks

  def date(text) = Date.iso8601(text)

  test "the event starts on the configured Friday and week 1 starts there" do
    assert_equal date("2026-11-13"), Weeks.event_start
    week = Weeks.for(date("2026-11-13"))
    assert_equal [ 1, date("2026-11-13"), date("2026-11-19") ], [ week.number, week.starts_on, week.ends_on ]
  end

  test "every day of a week is in that week, Friday to Thursday, and the next Friday starts the next one" do
    (date("2026-11-13")..date("2026-11-19")).each do |day|
      assert_equal 1, Weeks.for(day).number, day.to_s
      assert_equal date("2026-11-13"), Weeks.for(day).starts_on
    end
    assert_equal 2, Weeks.for(date("2026-11-20")).number
    assert_equal 4, Weeks.for(date("2026-12-04")).number
    assert_equal 5, Weeks.for(date("2026-12-11")).number
    assert_equal 7, Weeks.for(date("2026-12-25")).number
  end

  test "a time works as a date" do
    assert_equal 1, Weeks.for(Time.utc(2026, 11, 19, 23, 59, 59)).number
    assert_equal 2, Weeks.for(Time.utc(2026, 11, 20, 0, 0, 0)).number
  end

  test "dates before the event still have a Friday-to-Thursday week, numbered 0 and below" do
    before = Weeks.for(date("2026-11-12"))
    assert_equal [ 0, date("2026-11-06"), date("2026-11-12") ], [ before.number, before.starts_on, before.ends_on ]
    assert_equal date("2026-11-06"), Weeks.for(date("2026-11-06")).starts_on
    assert_equal(-1, Weeks.for(date("2026-10-30")).number)
    assert_equal(-9, Weeks.for(date("2026-09-04")).number)
    assert_predicate Weeks.for(date("2025-01-01")).starts_on, :friday?
  end

  test "it ports the Plinko week cases" do
    assert_equal date("2026-11-06")..date("2026-11-12"), Weeks.range_for(date("2026-11-12"))
    assert_equal date("2026-11-06")..date("2026-11-12"), Weeks.range_for(date("2026-11-06"))
    assert_equal date("2026-11-13")..date("2026-11-19"), Weeks.range_for(date("2026-11-13"))
    assert_equal 5, Weeks::START_WDAY
  end

  test "starting names the week only for a Friday on or after the event's first day" do
    assert_equal 1, Weeks.starting(date("2026-11-13")).number
    assert_equal 2, Weeks.starting(date("2026-11-20")).number
    assert_nil Weeks.starting(date("2026-11-14")), "a Saturday"
    assert_nil Weeks.starting(date("2026-11-19")), "a Thursday"
    assert_nil Weeks.starting(date("2026-11-06")), "a Friday before the event"
    assert_nil Weeks.starting(nil)
  end

  test "previous and next step a whole week and keep the numbers going" do
    week = Weeks.for(date("2026-11-20"))
    assert_equal [ 1, date("2026-11-13") ], [ week.previous.number, week.previous.starts_on ]
    assert_equal [ 3, date("2026-11-27") ], [ week.next.number, week.next.starts_on ]
    assert_equal 0, Weeks.for(date("2026-11-13")).previous.number
    assert_equal week, week.previous.next
  end

  test "include? and range cover Friday to Thursday inclusive" do
    week = Weeks.for(date("2026-11-13"))
    assert_equal date("2026-11-13")..date("2026-11-19"), week.range
    assert week.include?(date("2026-11-13"))
    assert week.include?(date("2026-11-19"))
    assert_not week.include?(date("2026-11-12"))
    assert_not week.include?(date("2026-11-20"))
  end

  test "the window is Friday 00:00 UTC up to, not including, the next Friday 00:00 UTC" do
    window = Weeks.for(date("2026-11-13")).window
    assert_equal Time.utc(2026, 11, 13)...Time.utc(2026, 11, 20), window
    assert window.cover?(Time.utc(2026, 11, 13, 0, 0, 0))
    assert window.cover?(Time.utc(2026, 11, 19, 23, 59, 59))
    assert_not window.cover?(Time.utc(2026, 11, 20, 0, 0, 0)), "Friday 00:00:00 belongs to the next week"
    assert_not window.cover?(Time.utc(2026, 11, 12, 23, 59, 59))
    next_window = Weeks.for(date("2026-11-20")).window
    assert_equal window.end, next_window.begin
  end

  test "current, recent and upcoming" do
    today = date("2026-11-25") # a Wednesday in week 2
    assert_equal 2, Weeks.current(today).number
    assert_equal [ 0, 1, 2 ], Weeks.recent(3, today: today).map(&:number), "oldest first, the current week last"
    assert_equal [ -1, 0, 1, 2 ], Weeks.recent(4, today: today).map(&:number), "not clipped to the event start"
    assert_equal [ 2, 3, 4 ], Weeks.upcoming(3, from: today).map(&:number), "the current week first"
    assert_equal [ 1, 2 ], Weeks.upcoming(2, from: date("2026-10-01")).map(&:number), "never before the first week"
  end

  test "started? follows the earliest time zone on Earth (UTC+14)" do
    week = Weeks.for(date("2026-11-13"))
    # 10:00 UTC on Thursday 12 November is already Friday 13 November in Kiritimati (UTC+14).
    assert Weeks.started?(week, Time.utc(2026, 11, 12, 10, 0))
    assert_not Weeks.started?(week, Time.utc(2026, 11, 12, 9, 59, 59))
    assert Weeks.started?(week, now: Time.utc(2026, 11, 13, 12))
    assert_not Weeks.started?(Weeks.for(date("2026-11-20")), Time.utc(2026, 11, 19, 9, 59))
  end

  test "started? accepts anything that has a starts_on, such as a quest" do
    quest = Quest.new(starts_on: date("2026-11-13"))
    assert quest.started?(now: Time.utc(2026, 11, 13, 1))
    assert_not quest.started?(now: Time.utc(2026, 11, 12, 1))
  end

  test "sql_week_start gives the same Friday as for, in the database" do
    days = (date("2026-10-28")..date("2026-12-06")).to_a
    sql = Weeks.sql_week_start("day")
    rows = ActiveRecord::Base.connection.select_rows(
      "SELECT day, #{sql} FROM (SELECT generate_series(DATE '2026-10-28', DATE '2026-12-06', INTERVAL '1 day')::date AS day) days"
    )
    assert_equal days.size, rows.size
    rows.each { |day, start| assert_equal Weeks.for(Date.iso8601(day.to_s)).starts_on, Date.iso8601(start.to_s), day.to_s }
  end

  test "sql_week_start refuses anything that is not a column name" do
    assert_raises(ArgumentError) { Weeks.sql_week_start("1; DROP TABLE users") }
    assert_equal "(facts.signed_up_on::date - ((EXTRACT(DOW FROM facts.signed_up_on)::int + 2) % 7))", Weeks.sql_week_start("facts.signed_up_on")
  end

  test "the config is read from game.yml and refuses a start that is not a Friday" do
    assert_equal date("2026-11-13"), Weeks::Config.current.starts_on
    assert_equal date("2026-11-20"), Weeks::Config.from_hash(starts_on: "2026-11-20").starts_on
    assert_equal date("2026-11-20"), Weeks::Config.from_hash(starts_on: date("2026-11-20")).starts_on
    assert_raises(ArgumentError) { Weeks::Config.from_hash(starts_on: "2026-11-14") }
    assert_raises(ArgumentError) { Weeks::Config.from_hash(starts_on: "soon") }
    assert_raises(KeyError) { Weeks::Config.from_hash({}) }
  end

  test "a different event start moves every week number" do
    Weeks::Config.instance_variable_set(:@current, Weeks::Config.new(starts_on: date("2026-11-20")))
    assert_equal 1, Weeks.for(date("2026-11-20")).number
    assert_equal 0, Weeks.for(date("2026-11-13")).number
    assert_nil Weeks.starting(date("2026-11-13"))
  ensure
    Weeks::Config.reset!
  end
end
