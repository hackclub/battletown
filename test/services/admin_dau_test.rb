require "test_helper"
require_relative "../support/dau_support"

# The definition of a daily active person (AdminMetrics): used the platform that day OR coded on a Hackatime project linked to one of
# their live Battletown projects, counted once, never staff / simulated players / testers / people who have not finished onboarding.
class AdminDauTest < ActiveSupport::TestCase
  include DauSupport

  TODAY = Date.new(2026, 11, 12) # a Thursday
  DAY = TODAY - 1

  setup do
    @original = ENV.values_at("ADMIN_HCA_UIDS", "ANALYTICS_EXCLUDE_HCA_UIDS")
    ENV.delete("ADMIN_HCA_UIDS")
    ENV.delete("ANALYTICS_EXCLUDE_HCA_UIDS")
  end

  teardown do
    ENV["ADMIN_HCA_UIDS"], ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = @original
    ENV.delete("ADMIN_HCA_UIDS") if @original.first.nil?
    ENV.delete("ANALYTICS_EXCLUDE_HCA_UIDS") if @original.last.nil?
  end

  def active(date = DAY) = active_by_date(today: TODAY).fetch(date)

  def weekly = AdminMetrics.call(today: TODAY).weekly.to_h { |week| [ week.starts_on, week.active_users ] }

  # --- 1: visits only ---

  test "a person who only used the platform is active that day" do
    used_platform(dau_person("visitor"), DAY)
    assert_equal 1, active
    assert_equal 0, active(DAY - 1)
  end

  # --- 2: codes on a linked project only ---

  test "coding on a linked project counts from the configured minimum, far below the 15-minute streak rule" do
    assert_equal 60, AdminMetrics::Config.current.dau_min_coded_seconds
    below = dau_person("below")
    link_hackatime(below, "below-proj")
    hackatime_time(below, DAY, 59, project: "below-proj")
    two = dau_person("two")
    link_hackatime(two, "two-proj")
    hackatime_time(two, DAY, 2 * MINUTE, project: "two-proj")
    long = dau_person("long")
    link_hackatime(long, "long-proj")
    hackatime_time(long, DAY, 2 * 3600, project: "long-proj")

    assert_equal 2, active, "59 seconds is not enough, 2 minutes and 2 hours are"
  end

  test "the minimum adds up the day's rows, and comes from config" do
    person = dau_person("split")
    link_hackatime(person, "split-proj")
    hackatime_time(person, DAY, 30, project: "split-proj")
    assert_equal 0, active
    hackatime_time(person, DAY, 30, project: "split-proj")
    assert_equal 1, active

    metrics = AdminMetrics.new(today: TODAY, minimum_seconds: 900, min_coded_seconds: 61)
    assert_equal 0, metrics.daily.find { |day| day.date == DAY }.active_users
  end

  test "the minimum must be a positive number of seconds, at most a day" do
    [ 0, -1, 1.5, "60", nil ].each do |bad|
      assert_raises(ArgumentError, bad.inspect) { AdminMetrics::Config.from_hash({ dau_min_coded_seconds: bad }) }
    end
    assert_raises(ArgumentError) { AdminMetrics::Config.from_hash({ dau_min_coded_seconds: 86_401 }) }
    assert_equal 1, AdminMetrics::Config.from_hash({ dau_min_coded_seconds: 1 }).dau_min_coded_seconds
  end

  # --- 3: codes only on an unlinked Hackatime project (the bug) ---

  test "coding only on a Hackatime project that is not linked to Battletown does not count" do
    person = dau_person("unlinked")
    hackatime_time(person, DAY, 3 * 3600, project: "some-other-thing") # in the ledger, so the old 15-minute rule counted them
    assert_equal 0, active
    assert_equal 0, weekly.values.sum

    link_hackatime(person, "linked-proj") # a link to a different Hackatime project does not make the other one count
    assert_equal 0, active
    hackatime_time(person, DAY, 2 * MINUTE, project: "linked-proj")
    assert_equal 1, active, "time on the linked project does"
  end

  test "the hours column still counts every project, the active number does not" do
    person = dau_person("both")
    link_hackatime(person, "linked-proj")
    hackatime_time(person, DAY, 1800, project: "linked-proj")
    hackatime_time(person, DAY, 1800, project: "unlinked-proj")
    day = AdminMetrics.call(today: TODAY).daily.find { |row| row.date == DAY }
    assert_equal [ 1, 3600 ], [ day.active_users, day.seconds ]
  end

  test "only Hackatime-sourced time counts: manual credits and staff adjustments do not" do
    person = dau_person("manual")
    link_hackatime(person, "proj")
    HourEntry.create!(user: person, local_date: DAY, seconds: 3600, source: "manual", hackatime_project: "proj", note: "Workshop", idempotency_key: "m-1")
    HourEntry.create!(user: person, local_date: DAY, seconds: 3600, source: "adjustment", hackatime_project: "proj", note: "Staff", idempotency_key: "a-1")
    assert_equal 0, active
  end

  # --- 4: both, counted once ---

  test "a person who used the platform and coded the same day is counted once, daily and weekly" do
    person = dau_person("both-sources")
    link_hackatime(person, "proj")
    used_platform(person, DAY)
    hackatime_time(person, DAY, 1200, project: "proj")
    hackatime_time(person, DAY, 600, project: "proj")
    assert_equal 1, active
    assert_equal 1, weekly.fetch(Date.new(2026, 11, 6))
  end

  test "a person who used the platform one day and coded another is active on both" do
    person = dau_person("two-days")
    link_hackatime(person, "proj")
    used_platform(person, DAY - 1)
    hackatime_time(person, DAY, 600, project: "proj")
    assert_equal [ 1, 1 ], [ active(DAY - 1), active(DAY) ]
    assert_equal 1, weekly.fetch(Date.new(2026, 11, 6)), "one person across the week"
  end

  # --- 5: staff, simulated players, testers, people who have not finished onboarding ---

  test "staff, simulated players, testers and people still onboarding are not counted, by either source" do
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = "tester-uid"
    ENV["ADMIN_HCA_UIDS"] = "staff-uid"
    flagged = dau_person("flagged")
    flagged.update_columns(analytics_excluded: true) # the stored flag (saves recompute it, so set it underneath)
    [ dau_person("real"), dau_person("staff", uid: "staff-uid"), dau_person("sim", uid: "sim!one"), dau_person("tester", uid: "tester-uid"), flagged,
      dau_person("onboarding", onboarded: false) ].each do |person|
      link_hackatime(person, "proj-#{person.id}")
      used_platform(person, DAY)
      hackatime_time(person, DAY - 1, 1200, project: "proj-#{person.id}")
    end

    assert_equal 1, active(DAY)
    assert_equal 1, active(DAY - 1)
    assert_equal 1, weekly.fetch(Date.new(2026, 11, 6))
  end

  test "presence from before a person finished onboarding does not count" do
    late = dau_person("late")
    late.update_columns(onboarded_at: Time.utc(2026, 11, 10, 12))
    used_platform(late, Date.new(2026, 11, 8)) # looked around while onboarding
    used_platform(late, Date.new(2026, 11, 10))
    used_platform(late, Date.new(2026, 11, 11))
    assert_equal [ 0, 1, 1 ], [ Date.new(2026, 11, 8), Date.new(2026, 11, 10), Date.new(2026, 11, 11) ].map { |date| active(date) }
  end

  # --- 6: archived or removed links ---

  test "a link on an archived project or one that was removed does not count" do
    archived = dau_person("archived")
    link_hackatime(archived, "old-proj", status: "archived")
    hackatime_time(archived, DAY, 1200, project: "old-proj")
    removed = dau_person("removed")
    project = link_hackatime(removed, "gone-proj")
    hackatime_time(removed, DAY, 1200, project: "gone-proj")
    assert_equal 1, active, "linked and live: counted"

    project.hackatime_links.destroy_all
    assert_equal 0, active
    archived.projects.first.unarchive!
    assert_equal 1, active, "unarchived: counted again"
  end

  test "a Hackatime project linked to someone else's project does not count for this person" do
    other = dau_person("other")
    link_hackatime(other, "shared-name")
    person = dau_person("me")
    hackatime_time(person, DAY, 1200, project: "shared-name")
    assert_equal 0, active
  end

  # --- 7: the date is the person's own local date, for both sources ---

  test "the day is each person's local date, the same one for visits and for coding" do
    east = dau_person("east", zone: "Brisbane") # UTC+10
    west = dau_person("west", zone: "Pacific Time (US & Canada)") # UTC-8
    [ east, west ].each { |person| link_hackatime(person, "proj-#{person.id}") }

    # East: 08:00 on 11 Nov local is 22:00 UTC on 10 Nov. The ledger and the day of presence both say 11 Nov.
    travel_to Time.utc(2026, 11, 10, 22) do
      assert_equal Date.new(2026, 11, 11), AnalyticsSiteDay.local_day(east)
      assert_equal Date.new(2026, 11, 10), AnalyticsSiteDay.local_day(west)
      AnalyticsSiteDay.touch(east)
      AnalyticsSiteDay.touch(west)
    end
    hackatime_time(east, Date.new(2026, 11, 11), 600, project: "proj-#{east.id}")
    hackatime_time(west, Date.new(2026, 11, 10), 600, project: "proj-#{west.id}")

    by_date = active_by_date(today: TODAY)
    assert_equal 1, by_date.fetch(Date.new(2026, 11, 11)), "east counts once, on its own 11 Nov"
    assert_equal 1, by_date.fetch(Date.new(2026, 11, 10)), "west counts once, on its own 10 Nov"
    assert_equal 0, by_date.fetch(Date.new(2026, 11, 9))
    assert_equal 2, weekly.fetch(Date.new(2026, 11, 6))
  end

  test "a local date ahead of the UTC today is not counted until UTC gets there" do
    east = dau_person("ahead", zone: "Brisbane")
    used_platform(east, TODAY + 1)
    assert_equal 0, active_by_date(today: TODAY).values.sum
    assert_equal 1, active_by_date(today: TODAY + 1).fetch(TODAY + 1)
  end

  test "coding dated before a person signed up does not count, as in the game" do
    person = dau_person("newcomer")
    person.update_columns(signed_up_on: DAY)
    link_hackatime(person, "proj")
    hackatime_time(person, DAY - 1, 1200, project: "proj") # Hackatime back-fill from before they joined
    assert_equal 0, active(DAY - 1)
    hackatime_time(person, DAY, 1200, project: "proj")
    assert_equal 1, active(DAY)
  end

  # --- 8: zero state ---

  test "with nobody there every day and week is zero, and the window is complete" do
    days = active_by_date(today: TODAY)
    assert_equal 28, days.size
    assert days.values.all?(&:zero?)
    assert_equal 8, weekly.size
    assert weekly.values.all?(&:zero?)
    assert_equal [ 0 ] * 14, AdminMetrics.daily_active(days: 14, today: TODAY).map(&:active_users)
  end

  # --- 9: weekly counts a person once per week ---

  test "the weekly figure counts a person once however many days and ways they were active" do
    busy = dau_person("busy")
    link_hackatime(busy, "proj")
    Date.new(2026, 11, 6).upto(Date.new(2026, 11, 12)) do |date|
      used_platform(busy, date)
      hackatime_time(busy, date, 1200, project: "proj")
    end
    once = dau_person("once")
    used_platform(once, Date.new(2026, 11, 12))
    previous = dau_person("previous")
    used_platform(previous, Date.new(2026, 11, 5)) # the Thursday before: last week
    used_platform(busy, Date.new(2026, 11, 5))

    result = weekly
    assert_equal 2, result.fetch(Date.new(2026, 11, 6))
    assert_equal 2, result.fetch(Date.new(2026, 10, 30))
    assert_equal 2, active(Date.new(2026, 11, 12)), "busy and once"
    assert_equal 2, active(Date.new(2026, 11, 5)), "busy and previous"
  end

  # --- aggregate only, and cheap ---

  test "the numbers are plain counts, and the daily active query count does not grow with the people" do
    count = lambda do
      queries = 0
      callback = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { AdminMetrics.daily_active(days: 14, today: TODAY) }
      queries
    end
    assert_equal 1, count.call
    5.times do |n|
      person = dau_person("many-#{n}")
      link_hackatime(person, "p#{n}")
      used_platform(person, DAY)
      hackatime_time(person, DAY - 1, 600, project: "p#{n}")
    end
    assert_equal 1, count.call
    assert_equal 5, active
  end
end
