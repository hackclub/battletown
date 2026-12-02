require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/stub_method"
require_relative "../support/dau_support"

# The "Daily active people" block at the top of /admin: the AdminMetrics definition (used the platform that day, or coded on a Hackatime project
# linked to a live Battletown project; staff / simulated players / testers / people still onboarding left out), read for 14 days in one query,
# aggregate only.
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
    code(people[7], TODAY - 1, 0.5) # half a minute: under the coding minimum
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

  test "the definition reads the minimum from the game config and links to the metrics page" do
    as_admin(@admin)
    get admin_root_path
    assert_select ".admin-dau__definition", text: /People who used Battletown or coded on a Hackatime project linked to it that day \(each person's own date; coding counts from 1 minute\)\. Leaves out staff, simulated players and test accounts\./
    assert_select ".admin-dau__definition a[href='#{admin_metrics_path}']", "All daily and weekly numbers"

    person = person("config")
    code(person, TODAY - 1, 1.5) # 90 seconds: active at a 60 second minimum, not at 2 minutes
    as_admin(@admin)
    get admin_root_path
    assert_equal "1", stat("Yesterday")
    config = AdminMetrics::Config.new(dau_min_coded_seconds: 2 * MINUTE)
    stub_method(AdminMetrics::Config, :current, ->(*) { config }) do
      get admin_root_path
    end
    assert_select ".admin-dau__definition", text: /coding counts from 2 minutes/
    assert_equal "0", stat("Yesterday")
  end

  test "a person who only browsed is counted, and a person who coded only on an unlinked Hackatime project is not" do
    used_platform(person("browser"), TODAY - 1)
    unlinked = person("unlinked")
    hackatime_time(unlinked, TODAY - 1, 3 * 3600, project: "not-linked")
    as_admin(@admin)
    get admin_root_path
    assert_equal "1", stat("Yesterday")
  end

  test "the dashboard, the metrics page and the snapshot agree on the same seeded data" do
    visitor = person("agree-visit")
    used_platform(visitor, TODAY - 1)
    coder = person("agree-code")
    code(coder, TODAY - 1, 2)
    both = person("agree-both")
    used_platform(both, TODAY - 1)
    code(both, TODAY - 1, 40)
    code(person("agree-today"), TODAY, 5)
    hackatime_time(person("agree-unlinked"), TODAY - 1, 3600, project: "elsewhere") # not counted anywhere
    as_admin(@admin)

    get admin_root_path
    assert_equal [ "1", "3" ], [ stat("Today so far"), stat("Yesterday") ]

    get admin_metrics_path
    rows = css_select("section[aria-labelledby=metrics-daily] tbody tr").to_h { |row| [ row.at_css("time")["datetime"], row.css("td")[0].text.strip ] }
    assert_equal [ "1", "3" ], [ rows[TODAY.iso8601], rows[(TODAY - 1).iso8601] ]
    weekly = css_select("section[aria-labelledby=metrics-weekly] tbody tr").first.css("td").first.text.strip
    assert_equal "4", weekly, "four different people this week"
    assert_equal [ 3, 4 ], [ AdminMetrics.call(today: TODAY).daily.find { |day| day.date == TODAY - 1 }.active_users, AdminMetrics.call(today: TODAY).weekly.last.active_users ]

    snapshot_day = Analytics::Snapshot.call(day: TODAY - 1)
    assert snapshot_day
    assert_equal 3, AnalyticsDailySnapshot.find_by!(day: TODAY - 1, key: "people.active").value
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
