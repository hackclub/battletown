require "test_helper"

# /admin/funnel: the one onboarding funnel. Staff only, with the same 404 as every other admin page.
class AdminFunnelPageTest < ActionDispatch::IntegrationTest
  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @admin = users(:onboarded)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def sign_in_admin
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    sign_in_as @admin
  end

  test "signed-out visitors and non-admins get a 404" do
    get "/admin/funnel"
    assert_response :not_found
    sign_in_as users(:new_user)
    get "/admin/funnel"
    assert_response :not_found
  end

  test "an admin sees every step in order, the sign-up week picker and the medians" do
    sign_in_admin
    get "/admin/funnel"

    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select ".admin-only h1", "Onboarding funnel"
    assert_select "table.admin-table", 2
    labels = css_select("table.admin-funnel__table tbody th[scope=row]").map { |cell| cell.children.first.text.strip }
    assert_equal OnboardingFunnel::KEYS.size, labels.size
    assert_equal "Visited the landing page or started onboarding", labels.first
    assert_equal "First purchase", labels.last
    assert_select "select[name=week] option", OnboardingFunnel::WEEKS + 1
    assert_select "select[name=week] option[value='']", "All time"
    assert_select "table caption", /Median time from sign-up/
    assert_select "[style]", 0
    assert_select "script:not([nonce])", 0
  end

  test "the sign-up week filter picks that week, and an unknown week is all time" do
    sign_in_admin
    week = OnboardingFunnel.weeks.second
    get "/admin/funnel", params: { week: week.starts_on.iso8601 }
    assert_response :success
    assert_select "select[name=week] option[selected][value=?]", week.starts_on.iso8601
    assert_select "caption", /signed up #{week.starts_on.iso8601} to #{week.ends_on.iso8601}/

    get "/admin/funnel", params: { week: "not-a-date" }
    assert_response :success
    assert_select "caption", /all time/
  end

  test "the biggest drop is marked once, with words" do
    sign_in_admin
    visitor = AnalyticsVisit.create!(visit_key: SecureRandom.urlsafe_base64(16), started_at: Time.current)
    AnalyticsEvent.create!(name: "landing_viewed", props: {}, occurred_at: Time.current, visit_id: visitor.id)
    get "/admin/funnel"

    assert_select "tr.admin-funnel__biggest", 1
    assert_select "tr.admin-funnel__biggest .badge", /Biggest drop/
  end

  test "the dashboard and the metrics page link to it, and neither shows a funnel table any more" do
    sign_in_admin
    get "/admin"
    assert_select "a[href=?]", "/admin/funnel"
    assert_select "table caption", text: /Onboarding funnel/, count: 0
    get "/admin/metrics"
    assert_select "a[href=?]", "/admin/funnel"
    assert_select "table caption", text: /Funnel/, count: 0
  end
end
