require "test_helper"
require_relative "../support/admin_sign_in"

# "How did you find Battletown?": the last onboarding question, a required free-text answer (Armand, 2026-11-30).
class OnboardingFoundTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  setup do
    @user = users(:new_user)
    @user.update!(onboarding_step: 5, prize_key: "tshirt", coding_time: "18:30", pace_minutes: 60, time_zone: "UTC", referral_source: nil, heard_about: nil)
    HackatimeConnection.create!(user: @user, hackatime_uid: "5151", access_token: "t" * 20, scopes: "profile read", connected_at: Time.current) if @user.hackatime_connection.nil?
    sign_in_as @user
    get onboarding_step_path("account") # Hackatime works, so this step passes by itself and opens "found"
    assert_redirected_to onboarding_step_path("found")
  end

  test "an empty answer is refused" do
    patch onboarding_step_path("found"), params: { user: { heard_about: "   " } }
    assert_response :unprocessable_content
    assert_nil @user.reload.heard_about
  end

  test "an answer is kept, tidied, and moves them on" do
    patch onboarding_step_path("found"), params: { user: { heard_about: "  my friend   Sam " } }
    assert_equal "my friend Sam", @user.reload.heard_about
    assert_response :redirect
  end
end
