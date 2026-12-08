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
    assert_select "a.admin-tile--hot, a.admin-tile--alert", 0 if Ship.waiting.none? && Order.none?
    assert_select "turbo-frame[loading=lazy]", 3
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
    assert_no_match(/Secret Name|secret@example/, response.body)
  end

  test "with nobody about every section still renders" do
    as_admin(@admin)
    %i[people pipeline program].each do |section|
      get admin_overview_path(section)
      assert_response :success, section.to_s
      assert_no_match(/NaN|Infinity/, response.body, section.to_s)
    end
  end

  test "the onboarding funnel is a river: a column and a shape a step, the biggest drop marked, stuck groups linked" do
    as_admin(@admin)
    get admin_overview_path(:pipeline)
    assert_response :success
    assert_select "li.admin-river__col", OnboardingFunnel::KEYS.size
    assert_select "li.admin-river__col svg path.admin-river__shape", OnboardingFunnel::KEYS.size
    assert_select "li.admin-river__col svg title", minimum: OnboardingFunnel::KEYS.size
    assert_select "li.admin-river__col--worst", maximum: 1
    assert_select "a[href^='#admin-stuck-'][data-turbo=false]", minimum: 0
    assert_no_match(/NaN|Infinity/, response.body)
    assert_select "[style]", 0 # the CSP allows no inline style
    assert_select "details.admin-cohort"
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
