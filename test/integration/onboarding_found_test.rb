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

  test "a quick answer is stored as its label" do
    patch onboarding_step_path("found"), params: { user: { heard_about: "YouTube", heard_about_other: "" } }
    assert_equal "YouTube", @user.reload.heard_about
    assert_response :redirect
  end

  test "a quick answer wins over words left in the Other box" do
    patch onboarding_step_path("found"), params: { user: { heard_about: "A friend", heard_about_other: "stale" } }
    assert_equal "A friend", @user.reload.heard_about
  end

  test "Other stores what they typed, and refuses an empty box" do
    patch onboarding_step_path("found"), params: { user: { heard_about: "Other", heard_about_other: "  a poster   at school " } }
    assert_equal "a poster at school", @user.reload.heard_about

    @user.update!(heard_about: nil, onboarding_step: 5)
    patch onboarding_step_path("found"), params: { user: { heard_about: "Other", heard_about_other: " " } }
    assert_response :unprocessable_content
    assert_nil @user.reload.heard_about
  end

  test "typed words with no chip picked (no scripts) are kept" do
    patch onboarding_step_path("found"), params: { user: { heard_about_other: "my cousin" } }
    assert_equal "my cousin", @user.reload.heard_about
  end

  test "the page offers each quick answer as a radio, with Other opening a text box" do
    get onboarding_step_path("found")
    OnboardingsHelper::HEARD_ABOUT_CHIPS.each do |chip|
      assert_select "fieldset label.toggle__label", text: chip
      assert_select "fieldset input[type=radio][name='user[heard_about]'][value=?]", chip
    end
    assert_select "input#user_heard_about_other[data-needs-text=user_heard_about_other_text]"
    assert_select "input#user_heard_about_other_text[type=text]"
  end

  test "a typed answer is shown as Other, a chip as itself, nothing as nothing" do
    helpers = ApplicationController.helpers
    assert_equal "Other", helpers.heard_about_choice("a poster")
    assert_equal "YouTube", helpers.heard_about_choice("youtube")
    assert_nil helpers.heard_about_choice(nil)
  end
end
