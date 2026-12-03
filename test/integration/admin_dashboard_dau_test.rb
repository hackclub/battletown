require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/stub_method"
require_relative "../support/dau_support"

# The "Daily active people" block at the top of /admin: the AdminMetrics HEADLINE (15 minutes of Hackatime time that day on a project linked to a live
# Battletown project; staff / simulated players / testers / people still onboarding left out) with the two secondary figures (used the platform,
# active either way) beneath it, read for 14 days in one query, aggregate only. /admin/metrics and the snapshot must agree with it.
class AdminDashboardDauTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include DauSupport

  NOW = Time.utc(2026, 11, 12, 15) # a Thursday
  TODAY = NOW.to_date

  setup do
    travel_to NOW
    @admin = users(:onboarded)
  end

  def person(label, uid: "dau-#{label}-#{SecureRandom.hex(3)}") = dau_person(label, uid: uid)

  # `minutes` of coding on a linked project (the person is given one on first use).
  def code(user, date, minutes)
    project = "proj-#{user.id}"
    link_hackatime(user, project) unless user.hackatime_links.exists?(hackatime_project: project)
    hackatime_time(user, date, (minutes * MINUTE).to_i, project: project)
  end

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  # The secondary sentence: [used the platform, active either way] for yesterday.
  def also = css_select(".admin-dau__also strong").map { |node| node.text.strip }

  def stat(label) = css_select(".admin-dau .admin-stat__item").find { |item| item.at_css("dt").text.strip.start_with?(label) }&.at_css("dd")&.text&.strip

  test "the block is the first thing under the page header, above the section links" do
    as_admin(@admin)
    get admin_root_path
    assert_response :success
    assert_select ".admin-dashboard > header.page-header + section.admin-dau + nav.admin-sections"
    assert_select "section.admin-dau h2", "Daily active people"
    assert_operator response.body.index("admin-dau"), :<, response.body.index("Waiting for you")
  end

  test "today, yesterday and the average of the 7 complete days match AdminMetrics for seeded hours" do
    # Active people by days back: today 3, yesterday 2, then 4, 0, 1, 5, 2, 6 (the 7 complete days are yesterday to 7 days back).
    people = Array.new(8) { |n| person("p#{n}") }
    counts = { 0 => 3, 1 => 2, 2 => 4, 3 => 0, 4 => 1, 5 => 5, 6 => 2, 7 => 6, 8 => 7 } # days back => active people
    counts.each { |back, active| people.first(active).each { |user| code(user, TODAY - back, 20) } }
    code(people[7], TODAY - 1, 14) # 14 minutes: under the headline minimum
    as_admin(@admin)

    get admin_root_path
    assert_response :success

    metrics = AdminMetrics.call(today: TODAY).daily.to_h { |day| [ day.date, day.active_users ] }
    assert_equal metrics[TODAY].to_s, stat("Today so far")
    assert_equal metrics[TODAY - 1].to_s, stat("Yesterday")
    assert_equal "3", stat("Today so far")
    assert_equal "2", stat("Yesterday")
    complete = (1..7).map { |back| metrics[TODAY - back] }
    assert_equal [ 2, 4, 0, 1, 5, 2, 6 ], complete
    assert_equal "2.9", stat("7-day average") # 20 / 7, one decimal
    assert_equal "Last Thursday", css_select(".admin-dau .admin-stat__item dt").map { |dt| dt.text.strip }.find { |text| text.start_with?("Last ") }
    assert_equal "6", stat("Last Thursday") # the same weekday a week ago
  end

  test "the average is a whole number when it is exact" do
    person = person("exact")
    (1..7).each { |back| code(person, TODAY - back, 30) }
    as_admin(@admin)
    get admin_root_path
    assert_equal "1", stat("7-day average")
  end

  test "the trend has 14 days, today last, as a text list with hidden bars and no inline style" do
    code(person("trend"), TODAY, 30)
    used_platform(person("trend-visitor"), TODAY) # a visit does not move the bar
    as_admin(@admin)
    get admin_root_path
    assert_select ".admin-dau__bars li", 14
    assert_select ".admin-dau__bars li:last-child .visually-hidden", text: "Thu 12 Nov: 1 active person (today, so far)"
    assert_select ".admin-dau__bars li:first-child .visually-hidden", text: "Fri 30 Oct: 0 active people"
    assert_select ".admin-dau__bar[aria-hidden=true]", 14
    assert_select ".admin-dau__bar[data-level='10']", 1
    assert_select ".admin-dau [style]", 0
    assert_select ".admin-dau script", 0
  end

  test "staff, simulated players and testers are not counted" do
    code(person("real"), TODAY - 1, 20)
    code(person("sim", uid: "sim!one"), TODAY - 1, 20)
    code(person("tester", uid: "tester-uid"), TODAY - 1, 20)
    code(@admin, TODAY - 1, 20)
    used_platform(@admin, TODAY - 1)
    flagged = person("flagged")
    flagged.update_columns(analytics_excluded: true) # the stored flag (saves recompute it, so set it underneath)
    code(flagged, TODAY - 1, 20)
    used_platform(flagged, TODAY - 1)
    onboarding = person("onboarding")
    onboarding.update_columns(onboarded_at: nil)
    code(onboarding, TODAY - 1, 20)
    used_platform(onboarding, TODAY - 1)
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = "tester-uid"
    as_admin(@admin)

    get admin_root_path
    assert_equal "1", stat("Yesterday")
  ensure
    ENV.delete("ANALYTICS_EXCLUDE_HCA_UIDS")
  end

  test "with nobody active every number is 0 and the page still renders" do
    as_admin(@admin)
    get admin_root_path
    assert_response :success
    [ "Today so far", "Yesterday", "7-day average", "Last Thursday" ].each { |label| assert_equal "0", stat(label), label }
    assert_select ".admin-dau__bars li", 14
    assert_select ".admin-dau__bar[data-level='0']", 14
  end

  test "it is aggregate only: no names, emails or ids" do
    code(person("privacy"), TODAY - 1, 20)
    as_admin(@admin)
    get admin_root_path
    block = css_select(".admin-dau").to_s
    assert_no_match(/Secret Name|secret@example|dau-privacy/, block)
  end

  test "the definition line names the headline, links to the metrics page, and reads the minimum from the game config" do
    as_admin(@admin)
    get admin_root_path
    assert_select ".admin-dau__definition", text: /People with at least 15 minutes of Hackatime time on a Battletown project that day\. Leaves out staff, simulated players and test accounts\./
    assert_select ".admin-dau__definition", text: /their own calendar date \(no time of day is kept\), so it is midnight to midnight Eastern Time for people in Eastern Time/
    assert_select ".admin-dau__definition a[href='#{admin_metrics_path}']", "All daily and weekly numbers"
    assert_no_match(/60 seconds|or a visit|used Battletown or coded/, css_select(".admin-dau").to_s)

    person = person("config")
    code(person, TODAY - 1, 16) # 16 minutes: active at 15, not at 20
    as_admin(@admin)
    get admin_root_path
    assert_equal "1", stat("Yesterday")
    config = AdminMetrics::Config.new(dau_min_coded_seconds: 20 * MINUTE, dau_either_min_coded_seconds: 60, dau_time_zone: "America/New_York")
    stub_method(AdminMetrics::Config, :current, ->(*) { config }) do
      get admin_root_path
    end
    assert_select ".admin-dau__definition", text: /at least 20 minutes of Hackatime time/
    assert_equal "0", stat("Yesterday")
  end

  test "the secondary row says how many used the platform and how many were active either way, with the data caveat" do
    visitor = person("also-visit")
    used_platform(visitor, TODAY - 1)
    two_minutes = person("also-two")
    code(two_minutes, TODAY - 1, 2)
    used_platform(two_minutes, TODAY - 1)
    code(person("also-code"), TODAY - 1, 40)
    code(person("also-brief"), TODAY - 1, 1)
    hackatime_time(person("also-unlinked"), TODAY - 1, 3 * 3600, project: "elsewhere")
    as_admin(@admin)

    get admin_root_path
    assert_equal "1", stat("Yesterday"), "only the 40 minute coder is in the headline"
    assert_equal [ "2", "4" ], also
    assert_select ".admin-dau__also", text: /Also, Wed 11 Nov: 2 used the platform \(visited while signed in\)\. 4 active either way \(visited, or coded at all on a linked project\)\./
    assert_select ".admin-dau__also", text: /Visit data starts Nov 26, and misses people who send Do Not Track or Global Privacy Control and any time analytics is paused\./
    assert_select ".admin-dau [style], .admin-dau script", 0
  end

  test "a person who only browsed is not in the headline, and a person who coded only on an unlinked Hackatime project is in nothing" do
    used_platform(person("browser"), TODAY - 1)
    unlinked = person("unlinked")
    hackatime_time(unlinked, TODAY - 1, 3 * 3600, project: "not-linked")
    as_admin(@admin)
    get admin_root_path
    assert_equal "0", stat("Yesterday")
    assert_equal [ "1", "1" ], also
  end

  test "the dashboard, the metrics page and the snapshot agree on the same seeded data" do
    visitor = person("agree-visit")
    used_platform(visitor, TODAY - 1)
    brief = person("agree-brief")
    code(brief, TODAY - 1, 2)
    used_platform(brief, TODAY - 1)
    coder = person("agree-code")
    code(coder, TODAY - 1, 15)
    both = person("agree-both")
    used_platform(both, TODAY - 1)
    code(both, TODAY - 1, 40)
    code(person("agree-today"), TODAY, 20)
    code(person("agree-short-today"), TODAY, 14)
    hackatime_time(person("agree-unlinked"), TODAY - 1, 3600, project: "elsewhere") # not counted anywhere
    as_admin(@admin)

    # Yesterday: headline 2 (coder, both), visited 3 (visitor, brief, both), either 4 (those three plus the 15-minute coder).
    get admin_root_path
    assert_equal [ "1", "2" ], [ stat("Today so far"), stat("Yesterday") ]
    assert_equal [ "3", "4" ], also

    get admin_metrics_path
    rows = css_select("section[aria-labelledby=metrics-daily] tbody tr").to_h { |row| [ row.at_css("time")["datetime"], row.css("td").map { |cell| cell.text.strip } ] }
    # columns: headline, bar, used the platform, active either way, hours, bar
    assert_equal [ "1", "0", "2" ], rows[TODAY.iso8601].values_at(0, 2, 3), "today: one headline person; nobody visited; the 14 minute coder is either-way"
    assert_equal [ "2", "3", "4" ], rows[(TODAY - 1).iso8601].values_at(0, 2, 3)
    weekly = css_select("section[aria-labelledby=metrics-weekly] tbody tr").first.css("td").map { |cell| cell.text.strip }
    assert_equal [ "3", "3", "6" ], weekly.values_at(0, 2, 3), "this week: three headline people, three visitors, six either way"

    day = AdminMetrics.call(today: TODAY).daily.find { |row| row.date == TODAY - 1 }
    assert_equal [ 2, 3, 4 ], [ day.active_users, day.visited, day.active_either ]

    Analytics::Snapshot.call(day: TODAY - 1)
    snapshot = AnalyticsDailySnapshot.where(day: TODAY - 1).pluck(:key, :value).to_h
    assert_equal [ 2, 3, 4 ], snapshot.values_at("people.active", "people.visited", "people.active_either")
  end

  test "the numbers come from one grouped query over 14 days, not the funnel and dropout queries" do
    assert_equal 1, count_queries { AdminMetrics.daily_active(days: 14, today: TODAY) }
    assert_equal 14, AdminMetrics.daily_active(days: 14, today: TODAY).size
    assert_equal AdminMetrics.new(today: TODAY, minimum_seconds: 900).daily.last(14).map { |day| [ day.date, day.active_users ] },
                 AdminMetrics.daily_active(days: 14, today: TODAY).map { |day| [ day.date, day.active_users ] }

    as_admin(@admin)
    labelled = []
    subscriber = ->(*, payload) { labelled << payload[:name] }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { get admin_root_path }
    assert_response :success
    assert_equal 1, labelled.count("AdminMetrics")
  end

  test "the page is a fixed handful of queries, however many people there are" do
    as_admin(@admin)
    get admin_root_path # warm up
    few = count_queries { get admin_root_path }
    12.times { |n| code(person("many-#{n}"), TODAY - (n % 9), 20) }
    assert_equal few, count_queries { get admin_root_path }
    assert_operator few, :<=, 20
  end

  test "the numbers are kept for five minutes: a reload runs no AdminMetrics or AdminStats query, but the waiting counts are read again" do
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    code(person("cached"), TODAY - 1, 20)
    as_admin(@admin)
    query_names = lambda do
      names = []
      ActiveSupport::Notifications.subscribed(->(*, payload) { names << payload[:name] }, "sql.active_record") { get admin_root_path }
      assert_response :success
      names
    end

    first = query_names.call
    assert_equal 1, first.count("AdminMetrics")
    assert_equal "1", stat("Yesterday")
    assert_select "p", /worked out at most every 5 minutes \(these at 10:00 EST\)\. The waiting counts are live\./ # 15:00 UTC

    code(person("later"), TODAY - 1, 20)
    second = query_names.call
    assert_equal 0, second.count("AdminMetrics")
    assert_equal 0, second.count("User Count"), "the sign-up and onboarding tables come from the cache too"
    assert_includes second, "Ship Count", "ships waiting for review is read live"
    assert_equal "1", stat("Yesterday"), "at most five minutes old"

    travel AdminCache::TTL + 1.second
    query_names.call
    assert_equal "2", stat("Yesterday")
  ensure
    Rails.cache = original
  end

  test "the page says its days are Eastern Time, and at 23:30 Eastern today is still that date though UTC has moved on" do
    london = person("london")
    london.update_columns(time_zone: "London")
    code(london, Date.new(2026, 12, 4), 20) # their 4 Dec, which starts at 19:00 on 3 Dec in New York
    code(person("eastern"), Date.new(2026, 12, 3), 20)

    travel_to Time.utc(2026, 12, 4, 4, 30) do # 23:30 EST on Thursday 3 Dec
      as_admin(@admin)
      get admin_root_path
      assert_response :success
      assert_select ".admin-dashboard__note", text: /Days on this page are Eastern Time dates, midnight to midnight\./
      assert_select ".admin-dau .admin-stat__item dt", "Today so far (Eastern Time)"
      assert_select ".admin-dau__trend figcaption", /last 14 days \(Eastern Time dates\), today on the right/
      assert_select ".admin-dau__bars li:last-child .visually-hidden", text: "Thu 3 Dec: 1 active person (today, so far)"
      assert_select "th", "Day (Eastern Time)"
      assert_select ".admin-dashboard__note", text: /\(these at 23:30 EST\)/
    end
    travel_to Time.utc(2026, 12, 4, 5, 30) do # 00:30 EST on Friday 4 Dec
      as_admin(@admin)
      get admin_root_path
      assert_select ".admin-dau__bars li:last-child .visually-hidden", text: "Fri 4 Dec: 1 active person (today, so far)"
      assert_equal "1", stat("Yesterday")
    end
  end

  test "a cached entry from before the change (v1, worked out on the UTC date) is never read back" do
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    stale = AdminCache::Entry.new(value: { dau_days: AdminMetrics.daily_active(days: 14).map { |day| day.with(active_users: 99) }, stats: AdminStats.call },
                                  computed_at: NOW)
    Rails.cache.write("admin-dashboard/v1/#{TODAY.iso8601}/900/60", stale)
    code(person("fresh"), TODAY - 1, 20)
    as_admin(@admin)
    get admin_root_path
    assert_equal "1", stat("Yesterday")
    assert Rails.cache.exist?("admin-dashboard/v2/America/New_York/#{TODAY.iso8601}/900/60"), "the key names the zone and the Eastern date"
  ensure
    Rails.cache = original
  end

  test "signed-out visitors and non-admins get the 404 and no numbers" do
    code(person("hidden"), TODAY - 1, 20)
    get admin_root_path
    assert_response :not_found
    assert_no_match(/Daily active people/, response.body)

    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    sign_in_as users(:new_user)
    get admin_root_path
    assert_response :not_found
    assert_no_match(/Daily active people/, response.body)
  end
end
