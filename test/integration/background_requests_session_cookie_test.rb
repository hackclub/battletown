require "test_helper"
require_relative "../support/profiles_helper"

# The session is a cookie with a sliding expiry, so a response that touches the session re-sends the whole cookie as that request saw it.
# A background request (the dashboard polls) that left before an OAuth start (POST /auth/github writes omniauth.state) and lands after it
# would overwrite the new cookie with the old one, and the callback then fails with csrf_detected. Background requests must never write it.
class BackgroundRequestsSessionCookieTest < ActionDispatch::IntegrationTest
  include ProfilesHelper

  # The test environment turns forgery protection off, which also stops pages storing a form token; these tests need production's behavior.
  setup do
    @user = users(:onboarded)
    @forgery_protection = ActionController::Base.allow_forgery_protection
  end

  teardown do
    ActionController::Base.allow_forgery_protection = @forgery_protection
    reset_omniauth
  end

  # The test sign-in posts without a form token, so sign in first and only then turn protection on.
  def sign_in_with_forgery_protection(user)
    sign_in_as user
    ActionController::Base.allow_forgery_protection = true
  end

  def session_cookie_headers
    Array(response.headers["Set-Cookie"]).join("\n").lines.grep(/_battletown_session=/)
  end

  test "the boss poll does not write the session cookie" do
    sign_in_with_forgery_protection @user
    get boss_fighters_path, headers: { "Accept" => "application/json" }
    assert_response :success
    assert_empty session_cookie_headers
  end

  test "the commit poll does not write the session cookie" do
    sign_in_with_forgery_protection @user
    get poll_commits_path, headers: { "Accept" => "application/json" }
    assert_response :success
    assert_empty session_cookie_headers
  end

  test "a prefetch and a background page fetch do not write the session cookie once it holds a form token" do
    sign_in_with_forgery_protection @user
    get dashboard_path # a real visit stores the CSRF token
    get dashboard_path, headers: { "X-Sec-Purpose" => "prefetch" }
    assert_response :success
    assert_empty session_cookie_headers
    get dashboard_path, headers: { BackgroundRequests::HEADER => "1" }
    assert_response :success
    assert_empty session_cookie_headers
  end

  test "a prefetch still writes the session while it holds no form token, so the token it renders is real" do
    ActionController::Base.allow_forgery_protection = true
    get root_path, headers: { "X-Sec-Purpose" => "prefetch" }
    assert_response :success
    assert_not_empty session_cookie_headers
  end

  test "a real page load still writes the session cookie" do
    sign_in_with_forgery_protection @user
    get dashboard_path
    assert_not_empty session_cookie_headers
  end

  test "a poll sent with a stale cookie cannot wipe state another request stored" do
    sign_in_with_forgery_protection @user
    stale_cookie = cookies["_battletown_session"]

    # Another request stores new session state (a real page load stores the CSRF token), as POST /auth/github stores the OAuth state.
    get dashboard_path
    fresh_cookie = cookies["_battletown_session"]
    assert_not_equal stale_cookie, fresh_cookie, "setup: a page load must have written new session state"

    # The poll left with the stale cookie and lands after the newer one was stored.
    cookies["_battletown_session"] = stale_cookie
    get boss_fighters_path, headers: { "Accept" => "application/json" }
    assert_response :success
    assert_empty session_cookie_headers
    assert_equal stale_cookie, cookies["_battletown_session"], "the poll must not touch the browser's cookie"
  end
end
