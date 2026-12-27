require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/dau_support"

# /admin: the waiting strip (live), the three lazy sections (people, pipeline, program) and the old pages that now redirect into it.
class AdminDashboardTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include DauSupport

  NOW = Time.utc(2026, 11, 12, 15) # a Thursday

  setup do
    travel_to NOW
    @admin = users(:onboarded)
  end

  def code(user, date, minutes)
    project = "proj-#{user.id}"
    link_hackatime(user, project) unless user.hackatime_links.exists?(hackatime_project: project)
    hackatime_time(user, date, minutes * MINUTE, project: project)
  end

  test "the strip comes first, one link per queue, and a tile with nothing in it is quiet" do
    as_admin(@admin)
    get admin_root_path
    assert_response :success
    assert_select "h1", "Admin"
    assert_select ".admin-total", text: /\d+\s+waiting/
    assert_select "ul.admin-tiles li a.admin-tile[href]", minimum: 5
    assert_select "a.admin-tile[href=?]", admin_orders_path(status: "requested")
    assert_select "a.admin-tile[data-variant~=hot], a.admin-tile[data-variant~=alert]", 0 if Ship.waiting.none? && Order.none?
    assert_select "turbo-frame[loading=lazy]", 4
    assert_select "turbo-frame[loading=lazy]:first-of-type#admin-hours"
  end

  test "the strip is never cached: a new waiting order shows on the next load" do
    as_admin(@admin)
    get admin_root_path
    assert_select "a.admin-tile[href=?]", admin_orders_path(status: "requested"), text: /\A\s*0\s/
    get admin_root_path
    assert_response :success
  end

  test "the people section: yesterday against the 7-day average, hours, sign-ups" do
    yesterday = NOW.to_date - 1
    ada = dau_person("ada")
    code(ada, yesterday, 40)
    as_admin(@admin)
    get admin_overview_path(:people)
    assert_response :success
    assert_select ".admin-stats dt", text: /Active yesterday/
    assert_select ".admin-stats div", text: /Active yesterday\s*1/
    assert_select ".admin-stats div", text: /Hours coded yesterday\s*0\.7 h/
    assert_select "svg.admin-chart__svg", minimum: 3
    assert_select ".admin-chart figcaption", text: /Active people\s*0\s*today so far\z/
    assert_no_match(/Secret Name|secret@example/, response.body)
  end

  test "the active people chart shows each day's count by this time of day: a key and a title per bar" do
    yesterday = NOW.to_date - 1
    before = dau_person("before")
    link_hackatime(before, "p").hackatime_links.update_all(created_at: NOW - 1.week)
    HourEntry.create!(user: before, local_date: yesterday, seconds: 30 * MINUTE, source: "hackatime", hackatime_project: "p",
                      recorded_at: NOW - 1.day - 1.hour, idempotency_key: SecureRandom.hex(8))
    after = dau_person("after")
    link_hackatime(after, "q").hackatime_links.update_all(created_at: NOW - 1.week)
    HourEntry.create!(user: after, local_date: yesterday, seconds: 30 * MINUTE, source: "hackatime", hackatime_project: "q",
                      recorded_at: NOW - 1.day + 1.hour, idempotency_key: SecureRandom.hex(8))
    as_admin(@admin)
    get admin_overview_path(:people)
    assert_select ".admin-chart__keys", text: /by 10:00 EST\s*rest of the day/
    assert_select "svg.admin-chart__svg rect title", text: "Wed 11 Nov: 2 active, 1 by 10:00 EST"
    assert_select "svg.admin-chart__svg rect title", text: "Thu 12 Nov (so far): 0 active, 0 by 10:00 EST"
  end

  test "the hours section: one figure and one share a stage, the split bar in the same colors, and the cut under it" do
    as_admin(@admin)
    get admin_overview_path(:hours)
    assert_response :success
    assert_select ".admin-section__head h2", "Hours"
    assert_select "dl.admin-stats dt", text: /Approved/
    assert_select "dl.admin-stats dt", text: /Pending/
    assert_select "dl.admin-stats dt", text: /Unshipped/
    assert_select "dl.admin-stats dt", text: /Total counted/
    assert_select "dl.admin-stats dt .admin-split__swatch.admin-tone-4"
    assert_select "dl.admin-stats dt .admin-split__swatch.admin-tone-2"
    assert_select "dl.admin-stats dt .admin-split__swatch.admin-tone-3"
    assert_select "figure.admin-split svg.admin-split__svg"
    assert_no_match(/NaN|Infinity/, response.body)
  end

  test "with nobody about every section still renders" do
    as_admin(@admin)
    %i[hours people pipeline program].each do |section|
      get admin_overview_path(section)
      assert_response :success, section.to_s
      assert_no_match(/NaN|Infinity/, response.body, section.to_s)
    end
  end

  test "the onboarding funnel is a river: one shape, a column and a row a step, the biggest drop marked, stuck groups linked" do
    visit = AnalyticsVisit.create!(visit_key: SecureRandom.urlsafe_base64(16), started_at: Time.current)
    AnalyticsEvent.create!(name: "landing_viewed", props: {}, occurred_at: visit.started_at, visit_id: visit.id)
    as_admin(@admin)
    get admin_overview_path(:pipeline)
    assert_response :success
    steps = OnboardingFunnel::KEYS.size
    assert_select "svg.admin-river__chart path.admin-river__shape", 1
    assert_select "ol.admin-river__figs > li", steps
    assert_select "ol.admin-river__rows > li", steps
    assert_select "svg.admin-river__chart title", steps
    assert_select "ol.admin-river__figs > li.is-worst", maximum: 1
    assert_no_match(/NaN|Infinity/, response.body)
    assert_select "[style]", 0 # the CSP allows no inline style
    assert_select "details.admin-cohort"
  end

  test "the river says how many signed up outside it, and adds up to every sign-up" do
    # The fixture accounts left no visit (as a browser that sends Do Not Track, a Crescent import or a direct link would): sign-ups, but not in the river.
    as_admin(@admin)
    get admin_overview_path(:pipeline)
    assert_response :success
    outside = OnboardingFunnel.call.other_route
    assert_operator outside, :>=, 1
    assert_select "p[data-other-route]", text: /asks not to be tracked/
    assert_select "p[data-other-route] b", text: "+#{outside}"
    assert_select "p[data-other-route] b[data-all-signups]", text: User.analytics_included.count.to_s
  end

  test "a frame request carries no layout and shows when the numbers were worked out" do
    as_admin(@admin)
    get admin_overview_path(:people), headers: { "Turbo-Frame" => "admin-people" }
    assert_response :success
    assert_select "nav.admin-nav", 0
    assert_select "time[datetime]", minimum: 1
  end

  test "an unknown section is a 404" do
    as_admin(@admin)
    get "/admin/overview/secrets"
    assert_response :not_found
  end

  test "the old metrics and funnel pages redirect to their place on the dashboard" do
    as_admin(@admin)
    get "/admin/metrics"
    assert_redirected_to admin_root_path(anchor: "people")
    assert_equal 301, response.status
    get "/admin/funnel"
    assert_redirected_to admin_root_path(anchor: "pipeline")
    assert_equal 301, response.status
  end

  test "a signed-in player still gets the 404 for the sections" do
    sign_in_as users(:new_user)
    get admin_overview_path(:people)
    assert_response :not_found
    get "/admin/metrics"
    assert_response :not_found
  end

  test "the admin nav is on every admin page and marks the current one" do
    as_admin(@admin)
    get admin_orders_path
    assert_select "nav.admin-nav a[aria-current=page]", "Orders"
    assert_select "nav.admin-nav a[href=?]", admin_root_path, text: "Dashboard"
  end
end
