require "test_helper"
require "open3"
require_relative "../support/hackatime_helper"

# HACKATIME_REQUIRED is the launch-day escape hatch (config.x.hackatime.required, read in config/application.rb only).
# Required (the default): onboarding_hackatime_test.rb. Optional: the account step recommends Hackatime and can be skipped,
# the last step and finishing no longer need a connection, and the dashboard's Hackatime panel still says to connect.
class OnboardingHackatimeOptionalTest < ActionDispatch::IntegrationTest
  include HackatimeHelper

  setup { OmniAuth.config.test_mode = true }

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def with_hackatime_required(value)
    original = Rails.configuration.x.hackatime.required
    Rails.configuration.x.hackatime.required = value
    yield
  ensure
    Rails.configuration.x.hackatime.required = original
  end

  def at_account_step(user)
    user.update!(onboarding_step: 5)
    sign_in_as user
  end

  # config/application.rb reads the variable at boot, so each value gets its own process.
  def required_after_boot(value)
    env = { "RAILS_ENV" => "test", "HACKATIME_REQUIRED" => value }
    out, status = Open3.capture2e(env, Rails.root.join("bin/rails").to_s, "runner", "print Rails.configuration.x.hackatime.required", chdir: Rails.root.to_s)
    assert status.success?, out
    out.lines.last.to_s.strip
  end

  test "the step is required unless HACKATIME_REQUIRED is 0 or false" do
    assert_equal "true", required_after_boot("")
    assert_equal "true", required_after_boot("1")
    assert_equal "false", required_after_boot("0")
    assert_equal "false", required_after_boot("False")
  end

  test "required by default: Continue to Hackatime, no Skip for now, and the server still refuses" do
    user = users(:new_user)
    at_account_step(user)
    get onboarding_step_path("account")
    assert_select "form[action='/auth/hackatime'] button", "Continue to Hackatime"
    assert_select "button", text: "Skip for now", count: 0
    patch onboarding_step_path("account")
    assert_redirected_to onboarding_step_path("account")
    assert_equal 5, user.reload.onboarding_step
  end

  test "optional: the account step passes with no screen, connected or not" do
    user = users(:new_user)
    with_hackatime_required(false) do
      at_account_step(user)
      get onboarding_step_path("account")
      assert_redirected_to onboarding_step_path("found")
    end
  end

  test "optional: with no connection the person goes through the last steps and finishes with no connection, then Hackatime is still asked for" do
    user = users(:new_user)
    user.update!(prize_key: "tshirt")
    with_hackatime_required(false) do
      at_account_step(user)
      get onboarding_step_path("account")
      assert_redirected_to onboarding_step_path("found")
      patch onboarding_step_path("found"), params: { user: { heard_about: "A friend" } }
      assert_redirected_to onboarding_step_path("celebrate")
      assert_equal 6, user.reload.onboarding_step
      get onboarding_step_path("celebrate")
      assert_response :success
      patch onboarding_step_path("celebrate")
      assert_redirected_to dashboard_path
    end
    assert user.reload.onboarded?
    assert_nil user.hackatime_connection

    get dashboard_path
    assert_response :success
    panel = Dashboard::Presenter.new(user: user).hackatime
    assert_equal :not_connected, panel.state
    assert_match(/Connect Hackatime/, panel.message)
  end

  test "optional: someone who did connect passes the step with no screen, and a lapsed connection does not block" do
    user = users(:new_user)
    with_hackatime_required(false) do
      connect_hackatime(user)
      at_account_step(user)
      get onboarding_step_path("account")
      assert_redirected_to onboarding_step_path("found")

      other = User.create!(hca_uid: "ident!lapsed-optional", onboarding_step: 6, prize_key: "tshirt")
      connect_hackatime(other, uid: "5252", needs_reconnect: true)
      reset!
      sign_in_as other
      patch onboarding_step_path("celebrate")
      assert_redirected_to dashboard_path
      assert other.reload.onboarded?
    end
  end

  test "optional: declining Hackatime says it can be connected later, not that it is needed" do
    with_hackatime_required(false) do
      at_account_step(users(:new_user))
      get "/auth/failure", params: { strategy: "hackatime", message: "access_denied" }
      assert_redirected_to onboarding_step_path("account")
      assert_match(/connect it later/, flash[:notice])
    end
    get "/auth/failure", params: { strategy: "hackatime", message: "access_denied" }
    assert_match(/need it to finish signing up/, flash[:notice])
  end
end
