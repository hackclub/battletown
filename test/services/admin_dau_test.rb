require "test_helper"
require_relative "../support/dau_support"

# The definition of a daily active person (AdminMetrics). HEADLINE: at least 15 minutes of Hackatime time that day on a project linked to one of the
# person's live Battletown projects; visits do not count. SECONDARY (the older definition, kept so its history is not lost): "visited" (a day of
# presence) and "active either way" (visited, or at least a minute of linked coding). Counted once a day, never staff / simulated players / testers /
# people who have not finished onboarding.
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

  # [headline, used the platform, active either way] on a date.
  def figures(date = DAY) = %i[active_users visited active_either].map { |figure| by_date(figure, today: TODAY).fetch(date) }

  def weekly_figures(starts_on = Date.new(2026, 11, 6))
    week = AdminMetrics.call(today: TODAY).weekly.find { |row| row.starts_on == starts_on }
    [ week.active_users, week.visited, week.active_either ]
  end

  # A person with `seconds` of Hackatime time on `date` on a project linked to one of their live projects.
  def coder(label, seconds, date: DAY)
    person = dau_person(label)
    link_hackatime(person, "proj-#{label}")
    hackatime_time(person, date, seconds, project: "proj-#{label}")
    person
  end

  test "the settings are 15 minutes for the headline and a minute for the either-way coding side" do
    assert_equal 900, AdminMetrics::Config.current.dau_min_coded_seconds
    assert_equal 60, AdminMetrics::Config.current.dau_either_min_coded_seconds
  end

  # --- (a) the 15-minute line ---

  test "14 minutes is not in the headline, 15 and 16 are" do
    coder("fourteen", 14 * MINUTE)
    coder("fifteen", 15 * MINUTE)
    coder("sixteen", 16 * MINUTE)
    coder("just-under", 899)
    assert_equal 2, active
    assert_equal [ 2, 0, 4 ], figures, "all four coded at least a minute, so they are active either way; nobody visited"
  end

  test "the headline adds up the day's rows on linked projects" do
    person = dau_person("split")
    link_hackatime(person, "one")
    link_hackatime(person, "two")
    hackatime_time(person, DAY, 7 * MINUTE, project: "one")
    assert_equal 0, active
    hackatime_time(person, DAY, 8 * MINUTE, project: "two") # another linked project: 7 + 8 = 15 minutes
    assert_equal 1, active
  end

  test "the headline minimum comes from config, and so does the either-way one" do
    coder("config", 20 * MINUTE)
    metrics = AdminMetrics.new(today: TODAY, minimum_seconds: 900, min_coded_seconds: 21 * MINUTE)
    day = metrics.daily.find { |row| row.date == DAY }
    assert_equal [ 0, 1 ], [ day.active_users, day.active_either ]
    metrics = AdminMetrics.new(today: TODAY, minimum_seconds: 900, either_min_coded_seconds: 21 * MINUTE)
    day = metrics.daily.find { |row| row.date == DAY }
    assert_equal [ 1, 0 ], [ day.active_users, day.active_either ]
  end

  test "both minimums must be a positive number of seconds, at most a day" do
    good = { dau_min_coded_seconds: 900, dau_either_min_coded_seconds: 60, dau_time_zone: "America/New_York" }
    %i[dau_min_coded_seconds dau_either_min_coded_seconds].each do |key|
      [ 0, -1, 1.5, "60", nil ].each do |bad|
        assert_raises(ArgumentError, "#{key} #{bad.inspect}") { AdminMetrics::Config.from_hash(good.merge(key => bad)) }
      end
      error = assert_raises(ArgumentError) { AdminMetrics::Config.from_hash(good.merge(key => 86_401)) }
      assert_includes error.message, key.to_s
      assert_equal 86_400, AdminMetrics::Config.from_hash(good.merge(key => 86_400)).public_send(key)
      assert_equal 1, AdminMetrics::Config.from_hash(good.merge(key => 1)).public_send(key)
    end
    assert_raises(KeyError) { AdminMetrics::Config.from_hash({ dau_min_coded_seconds: 900 }) }
    assert_raises(KeyError) { AdminMetrics::Config.from_hash(good.except(:dau_time_zone)) }
  end

  test "the days run in America/New_York from game.yml, and only an IANA zone name is accepted" do
    assert_equal "America/New_York", AdminMetrics::Config.current.dau_time_zone
    assert_equal "America/New_York", AdminClock.zone.tzinfo.identifier
    assert_equal "Eastern Time", AdminClock.label
    good = { dau_min_coded_seconds: 900, dau_either_min_coded_seconds: 60 }
    [ "Eastern Time (US & Canada)", "EST5EDT-ish", "-05:00", "", nil, 5, "America/New_York'; DROP TABLE users; --" ].each do |bad|
      error = assert_raises(ArgumentError, bad.inspect) { AdminMetrics::Config.from_hash(good.merge(dau_time_zone: bad)) }
      assert_includes error.message, "admin.dau_time_zone"
    end
    assert_equal "Europe/London", AdminMetrics::Config.from_hash(good.merge(dau_time_zone: "Europe/London")).dau_time_zone
  end

  test "the settings are read when the app boots, so a bad one stops it starting" do
    initializer = Rails.root.join("config/initializers/admin_metrics.rb").read
    assert_includes initializer, "after_initialize"
    assert_includes initializer, "AdminMetrics::Config.current"
  end

  # --- the Eastern day ---

  test "today is the Eastern date: 23:30 Eastern is still that day, 00:30 Eastern is the next, whatever the UTC date" do
    assert_equal Date.new(2026, 12, 3), AdminClock.today(Time.utc(2026, 12, 4, 4, 30)), "23:30 EST on 3 Dec is 04:30 UTC on 4 Dec"
    assert_equal Date.new(2026, 12, 4), AdminClock.today(Time.utc(2026, 12, 4, 5, 30)), "00:30 EST on 4 Dec"
    assert_equal Date.new(2026, 7, 3), AdminClock.today(Time.utc(2026, 7, 4, 3, 30)), "23:30 EDT on 3 Jul"
    assert_equal Date.new(2026, 7, 4), AdminClock.today(Time.utc(2026, 7, 4, 4, 30)), "00:30 EDT on 4 Jul"
  end

  test "an Eastern day is 23 hours on the spring change, 25 on the autumn one, and the days chain with no gap or overlap" do
    hours = ->(date) { AdminClock.window(date).then { |window| (window.end - window.begin) / 3600 } }
    assert_equal [ 24, 23, 24 ], [ hours.call(Date.new(2026, 3, 7)), hours.call(Date.new(2026, 3, 8)), hours.call(Date.new(2026, 3, 9)) ]
    assert_equal [ 24, 25, 24 ], [ hours.call(Date.new(2026, 10, 31)), hours.call(Date.new(2026, 11, 1)), hours.call(Date.new(2026, 11, 2)) ]
    (Date.new(2026, 1, 1)..Date.new(2027, 12, 31)).each_cons(2) do |day, following|
      assert_equal AdminClock.window(day).end, AdminClock.window(following).begin, day.iso8601
    end
  end

  test "PostgreSQL puts an instant on the same Eastern date as Ruby, around midnight and on both daylight saving days" do
    instants = [ Time.utc(2026, 12, 4, 4, 30), Time.utc(2026, 12, 4, 5, 30), Time.utc(2026, 3, 8, 4, 59, 59), Time.utc(2026, 3, 8, 5), Time.utc(2026, 3, 8, 6, 59),
                 Time.utc(2026, 3, 8, 7), Time.utc(2026, 3, 9, 3, 59, 59), Time.utc(2026, 3, 9, 4), Time.utc(2026, 11, 1, 3, 59, 59), Time.utc(2026, 11, 1, 4),
                 Time.utc(2026, 11, 1, 5, 30), Time.utc(2026, 11, 1, 6, 30), Time.utc(2026, 11, 2, 4, 59, 59), Time.utc(2026, 11, 2, 5) ]
    connection = ActiveRecord::Base.connection
    instants.each do |instant|
      sql = "SELECT #{AdminClock.sql_date('t.at')} FROM (SELECT CAST(#{connection.quote(instant.utc.strftime('%F %T'))} AS timestamp) AS at) AS t"
      assert_equal AdminClock.today(instant), connection.select_value(sql).to_date, instant.iso8601
    end
  end

  test "the default today of every staff number is the Eastern date: a person's date counts once the Eastern date reaches it" do
    london = dau_person("london", zone: "London")
    link_hackatime(london, "proj")
    hackatime_time(london, Date.new(2026, 12, 4), 20 * MINUTE, project: "proj") # coded at 02:00 on 4 Dec in London, 21:00 on 3 Dec in New York
    used_platform(london, Date.new(2026, 12, 4))

    travel_to Time.utc(2026, 12, 4, 4, 30) do # 23:30 EST on 3 Dec; the UTC date is already 4 Dec
      assert_equal Date.new(2026, 12, 3), AdminMetrics.call.today
      assert_equal Date.new(2026, 12, 3), AdminMetrics.daily_active(days: 14).last.date
      assert_equal 0, AdminMetrics.daily_active(days: 14).sum(&:active_users), "4 Dec is not shown until it is 4 Dec in New York"
      assert_equal Date.new(2026, 12, 3), AdminStats.call.signups_per_day.last.label.to_date
      assert_equal Date.new(2026, 12, 3), Analytics::Report.window("7").today
    end
    travel_to Time.utc(2026, 12, 4, 5, 30) do # 00:30 EST on 4 Dec
      today = AdminMetrics.daily_active(days: 14).last
      assert_equal [ Date.new(2026, 12, 4), 1, 1, 1 ], [ today.date, today.active_users, today.visited, today.active_either ]
    end
  end

  test "an Eastern person who codes at 23:30 and at 00:30 counts on two days, the same as their ledger dates, never twice on one" do
    eastern = dau_person("eastern", zone: "Eastern Time (US & Canada)")
    link_hackatime(eastern, "proj")
    travel_to(Time.utc(2026, 12, 4, 4, 30)) { AnalyticsSiteDay.touch(eastern) } # 23:30 EST on 3 Dec
    travel_to(Time.utc(2026, 12, 4, 5, 30)) { AnalyticsSiteDay.touch(eastern) } # 00:30 EST on 4 Dec
    assert_equal [ Date.new(2026, 12, 3), Date.new(2026, 12, 4) ], AnalyticsSiteDay.where(user: eastern).order(:day).pluck(:day)
    hackatime_time(eastern, Date.new(2026, 12, 3), 15 * MINUTE, project: "proj") # Hackatime's 3 Dec for them is midnight to midnight Eastern
    hackatime_time(eastern, Date.new(2026, 12, 4), 15 * MINUTE, project: "proj")

    days = AdminMetrics.daily_active(days: 3, today: Date.new(2026, 12, 4)).to_h { |day| [ day.date, [ day.active_users, day.visited, day.active_either ] ] }
    assert_equal({ Date.new(2026, 12, 2) => [ 0, 0, 0 ], Date.new(2026, 12, 3) => [ 1, 1, 1 ], Date.new(2026, 12, 4) => [ 1, 1, 1 ] }, days)
  end

  test "a person's coding on the daylight saving days counts once, on its own date: no day is merged into another or skipped" do
    eastern = dau_person("dst", zone: "Eastern Time (US & Canada)")
    link_hackatime(eastern, "proj")
    autumn = Date.new(2026, 10, 31)..Date.new(2026, 11, 2)
    spring = Date.new(2026, 3, 7)..Date.new(2026, 3, 9)
    (autumn.to_a + spring.to_a).each { |date| hackatime_time(eastern, date, 15 * MINUTE, project: "proj") }

    [ autumn, spring ].each do |days|
      counted = AdminMetrics.daily_active(days: 5, today: days.last + 1).to_h { |day| [ day.date, day.active_users ] }
      assert_equal [ 1, 1, 1 ], days.map { |date| counted.fetch(date) }, days.inspect
      assert_equal 0, counted.fetch(days.last + 1)
    end
  end

  # --- (b), (c) visits are secondary ---

  test "2 minutes of linked coding plus a visit is not in the headline, but is in used-the-platform and active-either-way" do
    person = coder("two-minutes", 2 * MINUTE)
    used_platform(person, DAY)
    assert_equal [ 0, 1, 1 ], figures
  end

  test "a person who only visited is not in the headline, but is in the other two" do
    used_platform(dau_person("visitor"), DAY)
    assert_equal [ 0, 1, 1 ], figures
    assert_equal [ 0, 0, 0 ], figures(DAY - 1)
    assert_equal [ 0, 1, 1 ], weekly_figures
  end

  test "a visit does not add to a person who codes 15 minutes: counted once in each figure" do
    person = coder("both", 20 * MINUTE)
    used_platform(person, DAY)
    assert_equal [ 1, 1, 1 ], figures
  end

  test "the either-way coding side starts at its own minimum: 59 seconds is nothing, a minute is either-way only" do
    coder("fifty-nine", 59)
    coder("sixty", 60)
    assert_equal [ 0, 0, 1 ], figures
  end

  # --- (d) unlinked Hackatime time ---

  test "coding only on a Hackatime project that is not linked to Battletown counts nowhere" do
    person = dau_person("unlinked")
    hackatime_time(person, DAY, 3 * 3600, project: "some-other-thing") # in the ledger, so the streak's 15-minute rule counts them
    assert_equal [ 0, 0, 0 ], figures
    assert_equal [ 0, 0, 0 ], weekly_figures

    link_hackatime(person, "linked-proj") # a link to a different Hackatime project does not make the other one count
    assert_equal [ 0, 0, 0 ], figures
    hackatime_time(person, DAY, 15 * MINUTE, project: "linked-proj")
    assert_equal [ 1, 0, 1 ], figures, "time on the linked project does"
  end

  test "the hours column still counts every project, the headline does not" do
    person = dau_person("hours")
    link_hackatime(person, "linked-proj")
    hackatime_time(person, DAY, 1800, project: "linked-proj")
    hackatime_time(person, DAY, 1800, project: "unlinked-proj")
    day = AdminMetrics.call(today: TODAY).daily.find { |row| row.date == DAY }
    assert_equal [ 1, 3600 ], [ day.active_users, day.seconds ]
    only_unlinked = dau_person("only-unlinked-hours")
    link_hackatime(only_unlinked, "linked-proj")
    hackatime_time(only_unlinked, DAY, 1000, project: "unlinked-proj") # nearly 17 minutes, none of it on a linked project
    assert_equal 1, active
  end

  test "a Hackatime project linked to someone else's project does not count for this person" do
    other = dau_person("other")
    link_hackatime(other, "shared-name")
    person = dau_person("me")
    hackatime_time(person, DAY, 20 * MINUTE, project: "shared-name")
    assert_equal [ 0, 0, 0 ], figures
  end

  # --- (e) archived or removed links ---

  test "a link on an archived project or one that was removed does not count" do
    archived = dau_person("archived")
    link_hackatime(archived, "old-proj", status: "archived")
    hackatime_time(archived, DAY, 20 * MINUTE, project: "old-proj")
    removed = dau_person("removed")
    project = link_hackatime(removed, "gone-proj")
    hackatime_time(removed, DAY, 20 * MINUTE, project: "gone-proj")
    assert_equal [ 1, 0, 1 ], figures, "linked and live: counted"

    project.hackatime_links.destroy_all
    assert_equal [ 0, 0, 0 ], figures
    archived.projects.first.unarchive!
    assert_equal [ 1, 0, 1 ], figures, "unarchived: counted again"
  end

  # --- (f) manual credits, adjustments ---

  test "only Hackatime-sourced time counts: manual credits and staff adjustments do not" do
    person = dau_person("manual")
    link_hackatime(person, "proj")
    HourEntry.create!(user: person, local_date: DAY, seconds: 3600, source: "manual", hackatime_project: "proj", note: "Workshop", idempotency_key: "m-1")
    HourEntry.create!(user: person, local_date: DAY, seconds: 3600, source: "adjustment", hackatime_project: "proj", note: "Staff", idempotency_key: "a-1")
    assert_equal [ 0, 0, 0 ], figures
  end

  test "an adjustment does not top up Hackatime time that is under 15 minutes" do
    person = coder("topped-up", 10 * MINUTE)
    HourEntry.create!(user: person, local_date: DAY, seconds: 10 * MINUTE, source: "adjustment", hackatime_project: "proj-topped-up", note: "Staff", idempotency_key: "a-2")
    assert_equal [ 0, 0, 1 ], figures
  end

  # --- (g) staff, simulated players, testers, people who have not finished onboarding ---

  test "staff, simulated players, testers and people still onboarding are not counted, in any figure" do
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = "tester-uid"
    ENV["ADMIN_HCA_UIDS"] = "staff-uid"
    flagged = dau_person("flagged")
    flagged.update_columns(analytics_excluded: true) # the stored flag (saves recompute it, so set it underneath)
    [ dau_person("real"), dau_person("staff", uid: "staff-uid"), dau_person("sim", uid: "sim!one"), dau_person("tester", uid: "tester-uid"), flagged,
      dau_person("onboarding", onboarded: false) ].each do |person|
      link_hackatime(person, "proj-#{person.id}")
      used_platform(person, DAY)
      hackatime_time(person, DAY, 20 * MINUTE, project: "proj-#{person.id}")
      hackatime_time(person, DAY - 1, 20 * MINUTE, project: "proj-#{person.id}")
    end

    assert_equal [ 1, 1, 1 ], figures(DAY)
    assert_equal [ 1, 0, 1 ], figures(DAY - 1)
    assert_equal [ 1, 1, 1 ], weekly_figures
  end

  test "presence from before a person finished onboarding does not count as a visit" do
    late = dau_person("late")
    late.update_columns(onboarded_at: Time.utc(2026, 11, 10, 12))
    used_platform(late, Date.new(2026, 11, 8)) # looked around while onboarding
    used_platform(late, Date.new(2026, 11, 10))
    used_platform(late, Date.new(2026, 11, 11))
    dates = [ Date.new(2026, 11, 8), Date.new(2026, 11, 10), Date.new(2026, 11, 11) ]
    assert_equal [ 0, 1, 1 ], dates.map { |date| by_date(:visited, today: TODAY).fetch(date) }
    assert_equal [ 0, 0, 0 ], dates.map { |date| active(date) }
  end

  # --- (h) the date is the person's own local date (the ledger keeps no time of day, so it cannot be re-cut at Eastern midnight) ---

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
    hackatime_time(east, Date.new(2026, 11, 11), 20 * MINUTE, project: "proj-#{east.id}")
    hackatime_time(west, Date.new(2026, 11, 10), 20 * MINUTE, project: "proj-#{west.id}")

    assert_equal [ 1, 1, 1 ], figures(Date.new(2026, 11, 11)), "east counts once, on its own 11 Nov"
    assert_equal [ 1, 1, 1 ], figures(Date.new(2026, 11, 10)), "west counts once, on its own 10 Nov"
    assert_equal [ 0, 0, 0 ], figures(Date.new(2026, 11, 9))
    assert_equal [ 2, 2, 2 ], weekly_figures
  end

  test "a local date ahead of the Eastern today is not counted until the Eastern date gets there" do
    east = dau_person("ahead", zone: "Brisbane")
    link_hackatime(east, "proj")
    used_platform(east, TODAY + 1)
    hackatime_time(east, TODAY + 1, 20 * MINUTE, project: "proj")
    assert_equal 0, active_by_date(today: TODAY).values.sum
    assert_equal 0, by_date(:visited, today: TODAY).values.sum
    assert_equal 1, active_by_date(today: TODAY + 1).fetch(TODAY + 1)
    assert_equal 1, by_date(:visited, today: TODAY + 1).fetch(TODAY + 1)
  end

  test "coding dated before a person signed up does not count, as in the game" do
    person = dau_person("newcomer")
    person.update_columns(signed_up_on: DAY)
    link_hackatime(person, "proj")
    hackatime_time(person, DAY - 1, 20 * MINUTE, project: "proj") # Hackatime back-fill from before they joined
    assert_equal [ 0, 0, 0 ], figures(DAY - 1)
    hackatime_time(person, DAY, 20 * MINUTE, project: "proj")
    assert_equal [ 1, 0, 1 ], figures(DAY)
  end

  # --- zero state ---

  test "with nobody there every figure, day and week is zero, and the window is complete" do
    %i[active_users visited active_either].each do |figure|
      days = by_date(figure, today: TODAY)
      assert_equal 28, days.size
      assert days.values.all?(&:zero?), figure.to_s
    end
    weeks = AdminMetrics.call(today: TODAY).weekly
    assert_equal 8, weeks.size
    assert weeks.all? { |week| [ week.active_users, week.visited, week.active_either ] == [ 0, 0, 0 ] }
    assert_equal [ 0 ] * 14, AdminMetrics.daily_active(days: 14, today: TODAY).map(&:active_users)
  end

  # --- (i) weekly counts a person once per week ---

  test "the weekly figures count a person once however many days and ways they were active" do
    busy = dau_person("busy")
    link_hackatime(busy, "proj")
    Date.new(2026, 11, 6).upto(Date.new(2026, 11, 12)) do |date|
      used_platform(busy, date)
      hackatime_time(busy, date, 20 * MINUTE, project: "proj")
    end
    once = dau_person("once")
    used_platform(once, Date.new(2026, 11, 12))
    coder("previous", 20 * MINUTE, date: Date.new(2026, 11, 5)) # the Thursday before: last week
    used_platform(busy, Date.new(2026, 11, 5))

    assert_equal [ 1, 2, 2 ], weekly_figures, "busy once for the headline; busy and once visited; busy and once either way"
    assert_equal [ 1, 1, 2 ], weekly_figures(Date.new(2026, 10, 30)), "the Thursday before: previous coded, busy only visited"
    assert_equal [ 1, 2, 2 ], [ by_date(:active_users, today: TODAY)[Date.new(2026, 11, 12)], by_date(:visited, today: TODAY)[Date.new(2026, 11, 12)], by_date(:active_either, today: TODAY)[Date.new(2026, 11, 12)] ]
  end

  test "a person who visited one day and coded 15 minutes another is in the headline only on the second" do
    person = dau_person("two-days")
    link_hackatime(person, "proj")
    used_platform(person, DAY - 1)
    hackatime_time(person, DAY, 20 * MINUTE, project: "proj")
    assert_equal [ 0, 1, 1 ], figures(DAY - 1)
    assert_equal [ 1, 0, 1 ], figures(DAY)
    assert_equal [ 1, 1, 1 ], weekly_figures, "one person across the week"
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
      hackatime_time(person, DAY - 1, 20 * MINUTE, project: "p#{n}")
    end
    assert_equal 1, count.call
    assert_equal [ 0, 5, 5 ], figures(DAY)
    assert_equal [ 5, 0, 5 ], figures(DAY - 1)
  end
end
