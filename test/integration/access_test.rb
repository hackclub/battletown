require "test_helper"

class AccessTest < ActionDispatch::IntegrationTest
  setup do
    OmniAuth.config.test_mode = true
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  test "un-onboarded users are sent to onboarding from the dashboard" do
    sign_in_as users(:new_user)
    get "/dashboard"
    assert_redirected_to onboarding_path
    get "/onboarding"
    assert_redirected_to onboarding_step_path("prize")
    follow_redirect!
    assert_response :success
  end

  test "onboarded users see the dashboard and skip the landing page" do
    sign_in_as users(:onboarded)
    get "/dashboard"
    assert_response :success
    assert_select ".stage__prize", /#{Regexp.escape(Prize.find("tshirt").name)}/
    get "/"
    assert_redirected_to dashboard_path
  end

  test "the header and account-menu pages and their old addresses need a signed-in, onboarded person" do
    pages = [ profile_path, settings_path, shop_path, dashboard_path, projects_path, hackatime_path, settings_notifications_path ]
    pages.each do |path|
      get path
      assert_redirected_to root_path, "signed out: #{path}"
    end
    sign_in_as users(:new_user)
    pages.each do |path|
      get path
      assert_redirected_to onboarding_path, "not onboarded: #{path}"
    end
    delete logout_path
    sign_in_as users(:onboarded)
    [ player_path(users(:onboarded).public_slug), settings_path, shop_path, dashboard_path ].each do |path|
      get path
      assert_response :success, path
    end
    get profile_path
    assert_redirected_to player_path(users(:onboarded).public_slug)
    get hackatime_path
    assert_redirected_to settings_path(anchor: "hackatime")
    get settings_notifications_path
    assert_redirected_to settings_path(anchor: "notifications")
  end

  test "a session pointing at a deleted user is cleared" do
    sign_in_as users(:onboarded)
    users(:onboarded).destroy
    get "/dashboard"
    assert_redirected_to root_path
    assert_nil session[:user_id]
  end
end
