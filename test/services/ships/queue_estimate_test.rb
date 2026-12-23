require "test_helper"
require_relative "../../support/ships_test_support"

class ShipsQueueEstimateTest < ActiveSupport::TestCase
  include ShipsTestSupport

  Q = Ships::QueueEstimate
  NOW = Time.utc(2026, 11, 10, 17)

  def date(text) = Date.parse(text)

  test "the closure is Dec 25 2026 to Jan 3 2027 inclusive" do
    assert Q.closed?(date("2026-12-25"))
    assert Q.closed?(date("2027-01-03"))
    assert_not Q.closed?(date("2026-12-24"))
    assert_not Q.closed?(date("2027-01-04"))
  end

  test "the date is place over the daily pace, from today" do
    # 14 reviews in the 7 days is 2 a day: place 6 needs 3 days
    assert_equal date("2026-11-13"), Q.expected_on(6, 14, date("2026-11-10"))
    assert_equal date("2026-11-11"), Q.expected_on(1, 14, date("2026-11-10"))
  end

  test "too few recent reviews gives no date" do
    assert_nil Q.expected_on(3, 4, date("2026-11-10"))
    assert_not_nil Q.expected_on(1, 5, date("2026-11-10"))
    assert_nil Q.expected_on(3, 0, date("2026-11-10"))
  end

  test "days in the closure count as zero progress and the date is never inside it" do
    # 7 reviews in 7 open days is 1 a day. From Dec 22, 3 days needed: Dec 23, 24, then Jan 4 (not Dec 25).
    assert_equal date("2027-01-04"), Q.expected_on(3, 7, date("2026-12-22"))
    # Started in the middle of the closure (3 open days in the last 7, 6 reviews: 2 a day), the first open day is Jan 4.
    assert_equal date("2027-01-04"), Q.expected_on(2, 6, date("2026-12-28"))
    assert_equal date("2027-01-05"), Q.expected_on(3, 6, date("2026-12-28"))
    # Whatever the place, the answer is outside the closure.
    (1..40).each { |place| assert_not Q.closed?(Q.expected_on(place, 7, date("2026-12-20"))) }
  end

  test "the pace is per open day: a window partly in the closure does not slow it" do
    # On Jan 5 the last 7 days (Dec 30..Jan 5) hold only 2 open days (Jan 4 and 5; Dec 30 to Jan 3 are closed), so 8 reviews is 4 a day, not 8/7.
    open_days = (date("2026-12-30")..date("2027-01-05")).count { |d| !Q.closed?(d) }
    assert_equal 2, open_days
    assert_equal date("2027-01-06"), Q.expected_on(1, 8, date("2027-01-05"))
  end

  test "a fractional pace on Dec 24 rounds the days up and jumps the closure" do
    # Dec 18..24 are 7 open days, so 5 reviews is 5/7 a day: place 1 needs ceil(1.4) = 2 days. Day 1 is Jan 4 (Dec 25 to Jan 3 are closed), day 2 Jan 5.
    assert_equal date("2027-01-05"), Q.expected_on(1, 5, date("2026-12-24"))
    # 7 reviews is 1 a day: one day on skips straight to Jan 4.
    assert_equal date("2027-01-04"), Q.expected_on(1, 7, date("2026-12-24"))
  end

  test "the recent count is decided ships of measured people in the last 7 Eastern days" do
    user = users(:onboarded)
    sim = users(:new_user)
    sim.update_columns(analytics_excluded: true)
    decide = lambda do |owner, name, at, status: "approved"|
      insert_ship_sql!(raw_ship_values(owner, make_project(owner, name: name, hackatime: nil), status: status, submitted_at: at - 1.day,
                                       reviewed_at: at, created_at: at - 1.day, updated_at: at,
                                       approved_seconds: (status == "approved" ? 3600 : nil), rejection_reason: (status == "approved" ? nil : "No")))
    end
    decide.call(user, "A", NOW - 1.hour)
    decide.call(user, "B", NOW - 3.days, status: "rejected")
    decide.call(user, "C", NOW - 6.days, status: "changes_needed")
    decide.call(user, "Old", NOW - 8.days)
    decide.call(sim, "Excluded", NOW - 1.hour)
    insert_ship_sql!(raw_ship_values(user, make_project(user, name: "Waiting", hackatime: nil), submitted_at: NOW - 1.hour))
    assert_equal 3, Q.recent_reviews_count(NOW)
  end

  test "the recent count is cached" do
    store = ActiveSupport::Cache::MemoryStore.new
    original = Rails.cache
    Rails.cache = store
    begin
      assert_equal 0, Q.recent_reviews_count(NOW)
      user = users(:onboarded)
      insert_ship_sql!(raw_ship_values(user, make_project(user, hackatime: nil), status: "approved", approved_seconds: 3600, reviewed_at: NOW - 1.hour))
      assert_equal 0, Q.recent_reviews_count(NOW)
    ensure
      Rails.cache = original
    end
    assert_equal 1, Q.recent_reviews_count(NOW)
  end

  test "no open day in the window gives no date" do
    assert_nil Q.expected_on(1, 9, date("2027-01-03"))
  end

  test "place follows the order reviewers work in, and a re-shipped ship goes to the back" do
    user = users(:onboarded)
    3.times do |i|
      insert_ship_sql!(raw_ship_values(user, make_project(user, name: "P#{i}", hackatime: nil), submitted_at: NOW - (3 - i).days, created_at: NOW - 4.days, updated_at: NOW - 4.days))
    end
    waiting = Ship.where(user_id: user.id).order(:submitted_at).to_a
    assert_equal [ 1, 2, 3 ], waiting.map { |ship| Q.place(ship) }
    # sent back: no longer waiting, so it leaves the line and the others move up
    waiting.first.update_columns(status: "changes_needed", reviewed_at: NOW, rejection_reason: "Needs work")
    assert_equal [ 1, 2 ], waiting.drop(1).map { |ship| Q.place(ship) }
    # re-shipped: a new, later row, at the back
    insert_ship_sql!(raw_ship_values(user, waiting.first.project, submitted_at: NOW, created_at: NOW, updated_at: NOW))
    again = Ship.where(user_id: user.id).order(:id).last
    assert_equal 3, Q.place(again)
    assert_nil Q.for(waiting.first.reload, now: NOW)
  end

  test "for gives the wait, the place and the date, and nothing for a ship not waiting" do
    user = users(:onboarded)
    project = make_project(user)
    insert_ship_sql!(raw_ship_values(user, project, submitted_at: NOW - 90.minutes, created_at: NOW - 2.hours, updated_at: NOW - 2.hours))
    ship = Ship.where(user_id: user.id).last
    estimate = Q.for(ship, now: NOW, recent_reviews: 14)
    assert_equal 5400, estimate.waiting_for
    assert_equal 1, estimate.place
    assert_equal Date.new(2026, 11, 11), estimate.expected_on
    assert_nil Q.for(ship, now: NOW, recent_reviews: 2).expected_on
    ship.update_columns(status: "approved", approved_seconds: 3600, reviewed_at: NOW)
    assert_nil Q.for(ship, now: NOW, recent_reviews: 14)
  end
end
