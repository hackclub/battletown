require "test_helper"

class SessionsTest < ActionDispatch::IntegrationTest
  setup do
    Flipper.enable(:terra_path)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(
      provider: "hack_club",
      uid: "ident!mock",
      extra: { raw_info: { name: "Mock", email: "mock@example.com", slack_id: "U999", verification_status: "verified", ysws_eligible: true } }
    )
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_via_hca
    post "/auth/hack_club"
    follow_redirect!
  end

  test "GET to the auth request path is not allowed" do
    OmniAuth.config.test_mode = false
    get "/auth/hack_club"
    assert_response :not_found
  end

  test "signup creates a user and sends them to onboarding" do
    assert_difference "User.count", 1 do
      sign_in_via_hca
    end
    assert_redirected_to onboarding_path
    user = User.find_by!(hca_uid: "ident!mock")
    assert_equal "U999", user.slack_id
    assert user.verification_verified?
  end

  test "returning onboarded user goes to the dashboard" do
    OmniAuth.config.mock_auth[:hack_club].uid = users(:onboarded).hca_uid
    assert_no_difference "User.count" do
      sign_in_via_hca
    end
    assert_redirected_to dashboard_path
  end

  test "referral captured before signup is stored on new users only" do
    get "/haven"
    sign_in_via_hca
    assert_equal "haven", User.find_by!(hca_uid: "ident!mock").referral_source

    delete "/logout"
    get "/terra"
    sign_in_via_hca
    assert_equal "haven", User.find_by!(hca_uid: "ident!mock").referral_source
  end

  test "sign-in resets the session to prevent fixation" do
    get "/haven"
    before = request.session.id.to_s
    sign_in_via_hca
    assert_not_equal before, request.session.id.to_s
    assert_nil session[:referral_source]
    assert_equal User.find_by!(hca_uid: "ident!mock").id, session[:user_id]
  end

  test "callback without a valid auth payload fails generically" do
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "other", uid: "x")
    sign_in_via_hca
    assert_redirected_to root_path
    assert_match(/couldn't sign you in/, flash[:alert])
    assert_nil session[:user_id]
  end

  test "failure endpoint does not echo parameters" do
    get "/auth/failure", params: { message: "<script>alert(1)</script>" }
    assert_redirected_to root_path
    assert_no_match(/script/, flash[:alert])
  end

  test "logout clears the session" do
    sign_in_via_hca
    delete "/logout"
    assert_redirected_to root_path
    assert_nil session[:user_id]
  end

  test "dev login is a 404 outside development" do
    assert_no_difference "User.count" do
      post "/dev_login"
    end
    assert_response :not_found
  end

  test "dev login works in development" do
    original = Rails.env
    begin
      Rails.env = "development"
      post "/dev_login"
    ensure
      Rails.env = original
    end
    assert_redirected_to onboarding_path
    assert_equal User.find_by!(hca_uid: "dev-user").id, session[:user_id]
  end

  test "dev login signs in as each fake YSWS address, and as dev@ for any other" do
    original = Rails.env
    begin
      Rails.env = "development"
      { "terra@example.com" => "dev-terra", "terra-one@example.com" => "dev-terra-one", "terra-none@example.com" => "dev-terra-none", "terra-paid@example.com" => "dev-terra-paid",
        "one@example.com" => "dev-one", "other@example.com" => "dev-user" }.each do |email, uid|
        delete "/logout"
        get "/dev_login", params: { email: email }
        expected = uid == "dev-user" ? "dev@example.com" : email
        assert_equal expected, User.find(session[:user_id]).email, email
        assert_equal uid, User.find(session[:user_id]).hca_uid, email
      end
    ensure
      Rails.env = original
    end
  end

  test "dev login copies the referral source on first sign-in only (first touch wins)" do
    original = Rails.env
    begin
      Rails.env = "development"
      get "/haven"
      post "/dev_login"
      assert_equal "haven", User.find_by!(hca_uid: "dev-user").referral_source

      delete "/logout"
      get "/terra"
      post "/dev_login"
    ensure
      Rails.env = original
    end
    assert_equal "haven", User.find_by!(hca_uid: "dev-user").referral_source
  end

  test "GET dev login is a 404 outside development" do
    assert_no_difference "User.count" do
      get "/dev_login", params: { to: "/dashboard" }
    end
    assert_response :not_found
    assert_nil session[:user_id]
  end

  test "GET dev login signs in and redirects to a local path in development" do
    original = Rails.env
    begin
      Rails.env = "development"
      get "/dev_login", params: { to: "/dashboard" }
    ensure
      Rails.env = original
    end
    assert_redirected_to "/dashboard"
    assert_equal User.find_by!(hca_uid: "dev-user").id, session[:user_id]
  end

  test "dev login gives the dev user a fake Hackatime link so it never chains to Hackatime (POST and GET)" do
    original_chain = Rails.configuration.x.hackatime.sign_in_chain
    original = Rails.env
    user = nil
    begin
      Rails.configuration.x.hackatime.sign_in_chain = true
      Rails.env = "development"
      post "/dev_login"
      assert_no_match(/sign-in\/hackatime/, response.location.to_s)
      user = User.find_by!(hca_uid: "dev-user")
      assert_match HackatimeConnection::UID_FORMAT, user.hackatime_connection.hackatime_uid

      user.hackatime_connection.update!(needs_reconnect: true)
      get "/dev_login", params: { to: "/dashboard" }
    ensure
      Rails.env = original
      Rails.configuration.x.hackatime.sign_in_chain = original_chain
    end
    assert_redirected_to "/dashboard"
    assert_not user.reload.hackatime_connection.needs_reconnect?
  end

  test "dev Hackatime fake is a no-op outside development" do
    user = User.create!(hca_uid: "someone")
    assert_nil Hca::DevFake.connect_hackatime!(user)
    assert_nil user.reload.hackatime_connection
  end

  test "GET dev login refuses a non-local destination" do
    [ "//evil.example", "https://evil.example", "/\\evil.example", "" ].each do |to|
      original = Rails.env
      begin
        Rails.env = "development"
        get "/dev_login", params: { to: to }
      ensure
        Rails.env = original
      end
      assert_redirected_to "/dashboard", "to=#{to.inspect}"
    end
  end
end
