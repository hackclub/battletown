require "test_helper"

# Every report and feature that groups by week reads Game::Weeks, so they all agree on where a week starts, on both sides of the event's
# first Friday (2026-11-13) and across the Thursday-to-Friday edge. Nothing here is clipped to the event start: weeks before it keep their
# Friday buckets, so early testers' numbers do not move.
class Game::WeeksConsumersTest < ActiveSupport::TestCase
  PRE_EVENT_FRIDAY = Date.new(2026, 11, 6)
  FIRST_FRIDAY = Date.new(2026, 11, 13)

  def add(user, date, seconds)
    HourEntry.create!(user: user, local_date: date, seconds: seconds, source: "manual", note: "test", idempotency_key: SecureRandom.hex(8))
  end

  # Every day from two weeks before the event to two weeks after: the Friday that starts each day's week, as Game::Weeks says.
  DAYS = ((FIRST_FRIDAY - 14)..(FIRST_FRIDAY + 14)).to_a.freeze

  test "Plinko's week is the event week for every date, before the event too" do
    DAYS.each { |date| assert_equal Game::Weeks.for(date).range, Plinko::Week.range(date), date.to_s }
    assert_equal PRE_EVENT_FRIDAY..(PRE_EVENT_FRIDAY + 6), Plinko::Week.range(Date.new(2026, 11, 12))
    assert_equal FIRST_FRIDAY..(FIRST_FRIDAY + 6), Plinko::Week.range(FIRST_FRIDAY)
  end

  test "the staff Plinko stats list the last eight weeks oldest first, across the event start, with only the current one partial" do
    user = users(:onboarded)
    drop = ->(date) { PlinkoDrop.create!(user: user, dropped_at: date.in_time_zone("UTC") + 12.hours, local_date: date, slot: 4, points: 50, seed: 1, idempotency_key: SecureRandom.hex(8)) }
    drop.call(Date.new(2026, 11, 12)) # Thursday, last week before the event
    drop.call(FIRST_FRIDAY)           # the event's first day
    drop.call(Date.new(2026, 11, 19))
    weekly = Plinko::AdminStats.call(today: Date.new(2026, 11, 19)).weekly
    assert_equal 8, weekly.size
    assert_equal FIRST_FRIDAY, weekly.last.starts_on
    assert_equal FIRST_FRIDAY - 49, weekly.first.starts_on
    assert_equal [ 1, 2 ], weekly.last(2).map(&:drops), "the Thursday belongs to the week before"
    assert_equal [ FIRST_FRIDAY + 6 ], weekly.select(&:partial).map(&:ends_on)
    assert(weekly.all? { |week| week.starts_on.friday? && week.ends_on == week.starts_on + 6 })
  end

  test "the staff hours table groups a project's days by event week, newest first, with pre-event Fridays kept" do
    by_week = Projects::CodedTime.by_week({ Date.new(2026, 11, 5) => 600, Date.new(2026, 11, 12) => 900, FIRST_FRIDAY => 1200, Date.new(2026, 11, 19) => 60 })
    assert_equal [ [ FIRST_FRIDAY, 1260 ], [ PRE_EVENT_FRIDAY, 900 ], [ Date.new(2026, 10, 30), 600 ] ], by_week
    assert_equal [], Projects::CodedTime.by_week({})
  end

  test "the email stats SQL is the same Friday arithmetic as Game::Weeks, and weeks are listed newest first" do
    user = users(:onboarded)
    { Time.utc(2026, 11, 12, 23, 59, 59) => "sent", Time.utc(2026, 11, 13) => "sent", Time.utc(2026, 11, 19, 23, 59, 59) => "failed" }.each_with_index do |(at, status), index|
      Notification.create!(user: user, kind: "ship_approved", channel: "email", status: status, subject_id: 1, scheduled_for: at, due_at: at,
                           idempotency_key: "week-test-#{index}").update_columns(created_at: at)
    end
    weeks = Notifications::Email::Stats.weekly(today: Date.new(2026, 11, 19))
    assert_equal [ FIRST_FRIDAY, PRE_EVENT_FRIDAY ], weeks.first(2).map(&:starts_on)
    assert_equal [ { "sent" => 1, "failed" => 1 }, { "sent" => 1 } ], weeks.first(2).map(&:counts)
    assert_equal [ true ] + Array.new(7, false), weeks.map(&:partial)
    assert_equal Game::Weeks.sql_week_start("created_at"), Notifications::Email::Stats::WEEK_START_SQL
  end

  test "the metrics weeks run oldest first to the current week, across the event start" do
    user = users(:onboarded)
    Project.create!(user: user, name: "Weeks", kind: "game").hackatime_links.create!(user_id: user.id, hackatime_project: "weeks-proj", link_method: "manual")
    [ Date.new(2026, 11, 12), FIRST_FRIDAY ].each do |date|
      HourEntry.create!(user: user, local_date: date, seconds: 3600, source: "hackatime", hackatime_project: "weeks-proj", idempotency_key: SecureRandom.hex(8))
    end
    weeks = AdminMetrics.call(today: Date.new(2026, 11, 14)).weekly
    assert_equal 8, weeks.size
    assert_equal [ PRE_EVENT_FRIDAY, FIRST_FRIDAY ], weeks.last(2).map(&:starts_on)
    assert_equal [ 1, 1 ], weeks.last(2).map(&:active_users)
    assert_equal [ false, true ], weeks.last(2).map(&:partial)
  end

  test "the returning-user weeks line up with the same Fridays" do
    teen = users(:new_user)
    WelcomeBackWindow.create!(user: teen, starts_on: Date.new(2026, 11, 12), ends_on: Date.new(2026, 11, 14), idle_days: 7)
    weeks = ReturningMetrics.call(today: Date.new(2026, 11, 14)).weeks
    assert_equal 8, weeks.size
    assert_equal [ PRE_EVENT_FRIDAY, FIRST_FRIDAY ], weeks.last(2).map(&:starts_on)
    assert_equal [ 1, 0 ], weeks.last(2).map(&:windows_started), "a window starting on the Thursday belongs to the week before the event"
  end
end
