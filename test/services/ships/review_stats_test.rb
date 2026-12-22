require "test_helper"
require_relative "../../support/ships_test_support"

class Ships::ReviewStatsTest < ActiveSupport::TestCase
  include ShipsTestSupport

  # A Wednesday, 15:00 UTC = 10:00 EST.
  NOW = Time.utc(2026, 12, 16, 15)

  setup do
    travel_to NOW
    @user = make_user("a")
    @project = Project.create!(user: @user, name: "P", kind: "game")
  end

  def make_user(tag, uid: nil)
    User.create!(hca_uid: uid || "rs-#{tag}-#{SecureRandom.hex(3)}", display_name: "U#{tag}", email: "#{tag}-#{SecureRandom.hex(3)}@example.test", time_zone: "UTC")
  end

  # A ship sent in `wait` seconds before it was decided at `decided_at` (or still waiting / withdrawn).
  def ship(wait: nil, decided_at: NOW - 1.day, status: "approved", user: @user, sent_at: nil)
    project = user == @user ? @project : Project.create!(user: user, name: "Q#{SecureRandom.hex(2)}", kind: "game")
    values = raw_ship_values(user, project, status: status)
    case status
    when "submitted", "withdrawn"
      values[:submitted_at] = sent_at || NOW - 3.hours
    else
      values[:submitted_at] = decided_at - wait
      values[:reviewed_at] = decided_at
      values[:approved_seconds] = 1800 if status == "approved"
      values[:rejection_reason] = "no" if %w[rejected changes_needed].include?(status)
    end
    insert_ship_sql!(values)
  end

  def snapshot = Ships::ReviewStats.compute(now: NOW)

  test "empty: nothing waiting, nothing decided, no weeks" do
    stats = snapshot
    assert_nil stats.typical_wait
    assert_equal [ 0, 0, 0 ], [ stats.decided_30d_count, stats.waiting_count, stats.decided_7d_count ]
    assert_empty stats.weeks
    assert_equal 30, stats.daily.size
    assert_equal 30, stats.window_days
    assert_equal NOW, stats.computed_at
  end

  test "typical wait is the median of decided ships in the last 30 days, approved, rejected and changes_needed all counted" do
    ship(wait: 1.hour); ship(wait: 3.hours, status: "rejected"); ship(wait: 5.hours, status: "changes_needed")
    ship(wait: 40.days, decided_at: NOW - 35.days) # outside the window
    stats = snapshot
    assert_equal 3.hours.to_i, stats.typical_wait
    assert_equal 3, stats.decided_30d_count
  end

  test "withdrawn ships are left out, and so are ships by staff, simulated players and listed testers" do
    ship(wait: 1.hour); ship(wait: 2.hours); ship(wait: 3.hours)
    ship(status: "withdrawn")
    ship(wait: 9.days, user: make_user("sim", uid: "sim!x"))
    ship(status: "submitted", user: make_user("sim2", uid: "sim!y"), sent_at: NOW - 10.days)
    stats = snapshot
    assert_equal 3, stats.decided_30d_count
    assert_equal 2.hours.to_i, stats.typical_wait
    assert_equal 0, stats.waiting_count
  end

  test "a figure from fewer than 3 ships is nil, and the count is still carried" do
    ship(wait: 1.hour); ship(wait: 2.hours)
    stats = snapshot
    assert_nil stats.typical_wait
    assert_equal 2, stats.decided_30d_count
    assert_nil stats.weeks.first.typical_wait
    assert_nil stats.weeks.first.longest_wait
    assert_equal 2, stats.weeks.first.decided_count
    ship(wait: 3.hours)
    assert_equal 2.hours.to_i, snapshot.typical_wait
  end

  test "waiting: count, oldest and median age (nil under 3), and the bucket edges" do
    ages = [ 1.hour, 1.day - 1, 1.day, 3.days - 1, 3.days, 7.days - 1, 7.days, 9.days ]
    ages.each { |age| ship(status: "submitted", sent_at: NOW - age) }
    stats = snapshot
    assert_equal 8, stats.waiting_count
    assert_equal({ under_a_day: 2, one_to_three_days: 2, three_to_seven_days: 2, over_a_week: 2 }, stats.waiting_buckets)
    assert_equal 9.days.to_i, stats.oldest_waiting_age
    assert_equal ((3.days - 1 + 3.days) / 2.0).round, stats.median_waiting_age
    assert_equal stats.waiting_count, stats.waiting_buckets.values.sum
  end

  test "oldest and median waiting age are nil under 3 waiting ships" do
    ship(status: "submitted", sent_at: NOW - 2.days); ship(status: "submitted", sent_at: NOW - 1.day)
    stats = snapshot
    assert_equal 2, stats.waiting_count
    assert_nil stats.oldest_waiting_age
    assert_nil stats.median_waiting_age
  end

  test "weeks are Eastern Monday to Sunday, newest first, with quiet weeks listed" do
    # Sun 2026-12-06 23:30 EST (04:30 UTC Mon the 7th) is still the week of Nov 30; Mon 2026-12-07 00:30 EST starts the next.
    sunday_late = Time.utc(2026, 12, 7, 4, 30)
    monday_early = Time.utc(2026, 12, 7, 5, 30)
    3.times { |i| ship(wait: (i + 1).hours, decided_at: sunday_late) }
    3.times { |i| ship(wait: (i + 1).days, decided_at: monday_early) }
    ship(wait: 1.hour, decided_at: Time.utc(2026, 11, 20, 18)) # the week of Nov 16, then a quiet week of Nov 23
    weeks = snapshot.weeks
    assert_equal [ Date.new(2026, 12, 14), Date.new(2026, 12, 7), Date.new(2026, 11, 30), Date.new(2026, 11, 23), Date.new(2026, 11, 16) ], weeks.map(&:starts_on)
    assert_equal weeks.map(&:starts_on).map { |d| d + 6 }, weeks.map(&:ends_on)
    assert(weeks.all? { |week| week.starts_on.monday? })
    by_start = weeks.index_by(&:starts_on)
    assert_equal [ 3, 2.days.to_i, 3.days.to_i ], [ by_start[Date.new(2026, 12, 7)].decided_count, by_start[Date.new(2026, 12, 7)].typical_wait, by_start[Date.new(2026, 12, 7)].longest_wait ]
    assert_equal [ 3, 2.hours.to_i, 3.hours.to_i ], [ by_start[Date.new(2026, 11, 30)].decided_count, by_start[Date.new(2026, 11, 30)].typical_wait, by_start[Date.new(2026, 11, 30)].longest_wait ]
    assert_equal 0, by_start[Date.new(2026, 11, 23)].decided_count
    assert_nil by_start[Date.new(2026, 11, 23)].typical_wait
  end

  test "daily covers the last 30 Eastern days, oldest first, and places a decision on its Eastern day" do
    3.times { |i| ship(wait: (i + 1).hours, decided_at: Time.utc(2026, 12, 15, 3, 30)) } # 22:30 EST on the 14th
    daily = snapshot.daily
    assert_equal Date.new(2026, 11, 17)..Date.new(2026, 12, 16), daily.first.date..daily.last.date
    day = daily.find { |d| d.date == Date.new(2026, 12, 14) }
    assert_equal [ 3, 2.hours.to_i ], [ day.decided_count, day.typical_wait ]
    assert_equal 0, daily.find { |d| d.date == Date.new(2026, 12, 15) }.decided_count
  end

  test "decided in the last 7 Eastern days" do
    ship(wait: 1.hour, decided_at: NOW - 2.days); ship(wait: 1.hour, decided_at: NOW - 8.days)
    assert_equal 1, snapshot.decided_7d_count
  end

  test "nearly_all_wait is the 90th percentile of the 30-day decided waits, nil under 10 ships" do
    9.times { |i| ship(wait: (i + 1).hours) }
    assert_nil snapshot.nearly_all_wait
    assert_equal 9, snapshot.decided_30d_count
    ship(wait: 10.hours)
    # waits 1..10 hours: p90 = 9 hours + 0.1 * (10 - 9) hours = 9.1 hours
    assert_equal (9.1 * 3600).round, snapshot.nearly_all_wait
    ship(wait: 40.days, decided_at: NOW - 35.days) # outside the 30 days
    assert_equal (9.1 * 3600).round, snapshot.nearly_all_wait
  end

  test "recent_typical_wait is the median of the last 7 days only, nil under 3 ships" do
    ship(wait: 1.hour, decided_at: NOW - 1.day); ship(wait: 3.hours, decided_at: NOW - 2.days)
    ship(wait: 20.hours, decided_at: NOW - 10.days); ship(wait: 30.hours, decided_at: NOW - 12.days)
    assert_nil snapshot.recent_typical_wait
    ship(wait: 5.hours, decided_at: NOW - 3.days)
    assert_equal 3.hours.to_i, snapshot.recent_typical_wait
    assert_equal 3, snapshot.decided_7d_count
    assert_equal 5, snapshot.decided_30d_count
  end

  test "pace bands from recent / typical, and nil when a figure is missing" do
    assert_equal :quicker, Ships::ReviewStats.pace(74, 100)
    assert_equal :normal, Ships::ReviewStats.pace(75, 100)
    assert_equal :normal, Ships::ReviewStats.pace(125, 100)
    assert_equal :slower, Ships::ReviewStats.pace(126, 100)
    assert_equal :slower, Ships::ReviewStats.pace(175, 100)
    assert_equal :much_slower, Ships::ReviewStats.pace(176, 100)
    assert_nil Ships::ReviewStats.pace(nil, 100)
    assert_nil Ships::ReviewStats.pace(100, nil)
    assert_nil snapshot.pace
  end

  test "pace in the snapshot compares the last week with the 30 days" do
    3.times { |i| ship(wait: 10.hours, decided_at: NOW - (20 + i).days) }
    3.times { |i| ship(wait: 20.hours, decided_at: NOW - (i + 1).days) }
    stats = snapshot # waits: 3 x 10h, 3 x 20h -> typical 15h; recent 20h; ratio 1.33
    assert_equal 15.hours.to_i, stats.typical_wait
    assert_equal 20.hours.to_i, stats.recent_typical_wait
    assert_equal :slower, stats.pace
  end

  test "recent_split counts the newest decisions with the waiting_buckets edges, nil under 10" do
    day = 1.day.to_i
    waits = [ 1.hour, day - 1, day, 2.days, 3.days - 1, 3.days, 5.days, 9.days, 2.hours ]
    waits.each_with_index { |wait, i| ship(wait: wait, decided_at: NOW - (i + 1).hours) }
    assert_nil snapshot.recent_split
    ship(wait: 4.hours, decided_at: NOW - 12.hours)
    assert_equal({ within_a_day: 4, one_to_three_days: 3, over_three_days: 3, sample: 10 }, snapshot.recent_split)
  end

  test "recent_split looks at the newest 100 only, whatever their dates" do
    ship_wait = 30.days.to_i
    101.times { |i| ship(wait: 2.hours, decided_at: NOW - 200.days + i.minutes) }
    ship(wait: ship_wait, decided_at: NOW - 100.days) # newer than all of those: in
    split = snapshot.recent_split
    assert_equal 100, split[:sample]
    assert_equal 1, split[:over_three_days]
    assert_equal 99, split[:within_a_day] # the oldest of the 102 is cut
    assert_equal 0, split[:one_to_three_days]
  end

  test "withdrawn, staff and simulated ships stay out of every new figure" do
    11.times { |i| ship(wait: (i + 1).hours) }
    before = snapshot
    ship(status: "withdrawn")
    ship(wait: 20.days, user: make_user("sim3", uid: "sim!z"))
    ship(wait: 20.days, status: "rejected", user: make_user("sim4", uid: "sim!w"))
    after = snapshot
    assert_equal before.nearly_all_wait, after.nearly_all_wait
    assert_equal before.recent_typical_wait, after.recent_typical_wait
    assert_equal before.pace, after.pace
    assert_equal before.recent_split, after.recent_split
    assert_equal 11, after.recent_split[:sample]
  end

  test "the page and /admin read the same median" do
    ship(wait: 1.hour); ship(wait: 3.hours); ship(wait: 9.hours)
    program = AdminOverview.program(today: NOW.to_date)
    assert_equal snapshot.typical_wait, program.decision.median_seconds
  end

  test "snapshot is cached for five minutes" do
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    first = Ships::ReviewStats.snapshot
    ship(wait: 1.hour); ship(wait: 1.hour); ship(wait: 1.hour)
    assert_equal first, Ships::ReviewStats.snapshot
    travel 6.minutes
    assert_equal 3, Ships::ReviewStats.snapshot.decided_30d_count
  ensure
    Rails.cache = original
  end
end
