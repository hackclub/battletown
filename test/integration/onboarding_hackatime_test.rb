require "test_helper"
require_relative "../support/hackatime_helper"

# Hackatime is a required step of onboarding: the account step offers Connect (never Continue) until it works, the server
# refuses to move on without it, and the OAuth round trip brings an unfinished person back to onboarding, not to /hackatime.
class OnboardingHackatimeTest < ActionDispatch::IntegrationTest
  include HackatimeHelper

  setup { OmniAuth.config.test_mode = true }

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    OmniAuth.config.mock_auth[:hackatime] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def mock_hackatime(uid: "4242", scope: "profile read")
    OmniAuth.config.mock_auth[:hackatime] = OmniAuth::AuthHash.new(
      provider: "hackatime", uid: uid, credentials: { "token" => SECRET_TOKEN, "scope" => scope }
    )
  end

  def at_account_step(user)
    user.update!(onboarding_step: 5)
    sign_in_as user
  end

  test "the account step is Step 2 of 2: a Continue to Hackatime button and nothing else to fill in" do
    at_account_step(users(:new_user))
    get onboarding_step_path("account")
    assert_response :success
    assert_select "h1", "Step 2 of 2: Hackatime"
    assert_select "form[action='/auth/hackatime'][method=post][data-turbo=false] button", "Continue to Hackatime"
    assert_select "select#user_referral_source", 0 # how they found us has its own step
    assert_select "form form", 0
  end
  test "without a connection the server will not finish the step either, whatever is posted" do
    user = users(:new_user)
    at_account_step(user)
    patch onboarding_step_path("account"), params: { user: { referral_source: "terra" } }
    assert_redirected_to onboarding_step_path("account")
    assert_equal 5, user.reload.onboarding_step
    assert_nil user.referral_source
    get onboarding_step_path("celebrate")
    assert_redirected_to onboarding_step_path("account")
  end
  test "the last step and finishing also need the connection, including one that lapsed after the account step" do
    user = users(:new_user)
    user.update!(onboarding_step: 6)
    sign_in_as user
    get onboarding_step_path("celebrate")
    assert_redirected_to onboarding_step_path("account")
    patch onboarding_step_path("celebrate")
    assert_redirected_to onboarding_step_path("account")
    assert_not user.reload.onboarded?

    connect_hackatime(user)
    get onboarding_step_path("celebrate")
    assert_response :success
    patch onboarding_step_path("celebrate")
    assert_redirected_to dashboard_path
    assert user.reload.onboarded?

    other = User.create!(hca_uid: "ident!lapsed", onboarding_step: 6)
    connect_hackatime(other, uid: "5151", needs_reconnect: true)
    reset!
    sign_in_as other
    patch onboarding_step_path("celebrate")
    assert_redirected_to onboarding_step_path("account")
    assert_not other.reload.onboarded?
  end

  test "a connection that needs reconnecting does not count, so the account step still shows" do
    user = users(:new_user)
    connect_hackatime(user, needs_reconnect: true)
    at_account_step(user)
    get onboarding_step_path("account")
    assert_response :success
    assert_select "button", "Continue to Hackatime"
    patch onboarding_step_path("account")
    assert_redirected_to onboarding_step_path("account")
    assert_equal 5, user.reload.onboarding_step
  end
  test "connecting during onboarding brings the person back, the step passes by itself, and no notice is set" do
    user = users(:new_user)
    user.update!(prize_key: "tshirt")
    at_account_step(user)
    mock_hackatime
    get "/auth/hackatime/callback"
    assert_redirected_to onboarding_step_path("account")
    assert_nil flash[:notice]
    assert user.reload.hackatime_connection.present?
    follow_redirect!
    assert_redirected_to onboarding_step_path("found") # Hackatime works: no screen
  end
  test "a Hackatime account that belongs to someone else is refused, and the person stays on the account step" do
    HackatimeConnection.create!(user: users(:onboarded), hackatime_uid: "4242", access_token: "x" * 20, scopes: "profile read", connected_at: Time.current)
    user = users(:new_user)
    at_account_step(user)
    mock_hackatime
    get "/auth/hackatime/callback"
    assert_redirected_to onboarding_step_path("account")
    assert_nil user.reload.hackatime_connection
    follow_redirect!
    assert_response :success
    assert_match(/That Hackatime account is already used by another Battletown account\./, response.body)
    assert_select "button", "Continue to Hackatime"
  end
  test "a refused or failed link goes back to the account step for someone still onboarding" do
    at_account_step(users(:new_user))
    get "/auth/failure", params: { strategy: "hackatime", message: "access_denied" }
    assert_redirected_to onboarding_step_path("account")
    get "/auth/failure", params: { strategy: "hackatime", message: "invalid_credentials" }
    assert_redirected_to onboarding_step_path("account")
  end

  test "someone who is already in is unaffected: the callback goes back to /hackatime with its notice, and the step never traps them" do
    user = users(:onboarded)
    sign_in_as user
    get onboarding_step_path("account")
    assert_response :success
    patch onboarding_step_path("account")
    assert_redirected_to onboarding_step_path("account")

    mock_hackatime(uid: "777")
    get "/auth/hackatime/callback"
    assert_redirected_to hackatime_path
    assert_equal "Hackatime connected.", flash[:notice]
  end
  test "a visitor with no account cannot reach the callback or the connect page" do
    get "/auth/hackatime/callback"
    assert_redirected_to root_path
    get hackatime_path
    assert_redirected_to root_path
  end

  test "the connect page and the dashboard no longer call Hackatime optional" do
    sign_in_as users(:onboarded)
    get hackatime_path
    assert_no_match(/optional/i, response.body[/Your connection.*?<\/section>/m].to_s)
  end
end
