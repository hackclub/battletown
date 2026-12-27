require "test_helper"

# The dashboard's timing beacon (POST /dashboard/timing): one log line of milliseconds, and nothing that counts as a visit.
class DashboardTimingTest < ActionDispatch::IntegrationTest
  include ThrottleWindow

  setup do
    OmniAuth.config.test_mode = true
    @attack_enabled = Rack::Attack.enabled
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
    freeze_throttle_window
    @user = users(:onboarded)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rack::Attack.cache.store.clear
    Rack::Attack.enabled = @attack_enabled
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def beacon(body) = post(dashboard_timing_path, params: body, as: :json)

  def timing_lines
    io = StringIO.new
    original = ActionController::Base.logger
    ActionController::Base.logger = ActiveSupport::Logger.new(io)
    yield
    io.string.lines(chomp: true).grep(/\Adashboard_timing/)
  ensure
    ActionController::Base.logger = original
  end

  test "the dashboard carries the beacon" do
    sign_in_as @user
    get dashboard_path
    assert_select "[data-controller='dashboard-timing'][data-dashboard-timing-url-value=?]", dashboard_timing_path, 1
  end

  test "a signed-in page's timings become one line with nothing but numbers" do
    sign_in_as @user
    lines = timing_lines do
      assert_no_difference -> { AnalyticsVisit.count + AnalyticsEvent.count } do
        beacon(kind: "load", ttfb: 180, dom: 420, load: 910, complete: 930, path: "/secret", user_id: @user.id)
      end
      assert_response :no_content
    end
    assert_equal [ "dashboard_timing kind=load ttfb=180 dom=420 load=910 complete=930" ], lines
    assert_nil response.headers["Set-Cookie"]
  end

  test "anything but whole milliseconds and a known kind is left out or refused" do
    sign_in_as @user
    lines = timing_lines do
      beacon(kind: "turbo", complete: 310, ttfb: "12 name=x", dom: -1, load: 10_000_000)
      assert_response :no_content
      beacon(kind: "other", complete: 310)
      assert_response :unprocessable_content
      beacon(kind: "load", complete: "310")
      assert_response :unprocessable_content
    end
    assert_equal [ "dashboard_timing kind=turbo complete=310" ], lines
  end

  test "signed out, too big, without the forgery token or too often: nothing is logged" do
    lines = timing_lines do
      beacon(kind: "load", complete: 1)
      assert_response :unauthorized
      sign_in_as @user
      post dashboard_timing_path, params: { kind: "load", complete: 1, padding: "x" * 2000 }.to_json, headers: { "Content-Type" => "application/json" }
      assert_response :forbidden
      original = ActionController::Base.allow_forgery_protection
      begin
        ActionController::Base.allow_forgery_protection = true
        beacon(kind: "load", complete: 1)
        assert_response :unprocessable_content
      ensure
        ActionController::Base.allow_forgery_protection = original
      end
    end
    assert_empty lines
    301.times { beacon(kind: "load", complete: 1) }
    assert_response :too_many_requests
  end
end
