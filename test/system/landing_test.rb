require "application_system_test_case"

# Smoke tests in a real browser: what request tests cannot see (assets served, importmap and Stimulus booting,
# a real form post through OmniAuth).
class LandingSystemTest < ApplicationSystemTestCase
  setup do
    OmniAuth.config.test_mode = true
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "the landing page renders and its JavaScript boots" do
    visit root_path

    assert_selector "h1 img[alt='Battletown']"
    assert_selector ".hero__tagline", text: /Build projects,\s+get gear/
    assert_selector "h2", text: "How it works"
    assert_selector "h2", text: "FAQ"
    # Turbo is imported by app/javascript/application.js through the importmap; if a pin 404s it never loads.
    assert_equal "object", page.evaluate_script("typeof window.Turbo")
  end

  test "joining from the landing page opens onboarding, and signing up at the end creates the account" do
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(
      provider: "hack_club", uid: "ident!system-test", extra: { raw_info: {} }
    )

    visit root_path
    assert_no_selector ".hero button.hero__signin" # the hero has no sign-in line any more
    first(".hero a.cta").click

    assert_current_path "/onboarding/age"
    skip_welcome
    find("label.choice", text: "I'm a teen").click
    assert_current_path "/onboarding/prize"
    assert_equal 0, User.where(hca_uid: "ident!system-test").count # nothing is saved before sign-up

    find("label.choice", match: :first).click
    assert_current_path "/onboarding/made"
    find("label.choice", text: "A few times").click
    assert_current_path "/onboarding/coding_when"
    find("label.choice", text: "After school").click
    assert_current_path "/onboarding/schedule"
    # The browser's own zone is sent with the step; nothing is asked. The slider's Continue sends the step.
    find(".onboarding__actions button").click
    assert_current_path "/onboarding/stops"
    find("label.choice", text: "I get stuck").click
    find(".onboarding__actions button").click
    click_button "Continue" if page.has_current_path?("/onboarding/stops_answer", wait: 2)
    assert_current_path "/onboarding/signup"
    button = find(".pledge__hold")
    page.driver.browser.action.click_and_hold(button.native).pause(duration: 1.6).release.perform # holding signs
    assert_current_path "/onboarding/account"
    assert_equal 1, User.where(hca_uid: "ident!system-test").count
  end

  # The selected look is only ever the inputs' state: pick, go on, come back, pick again, and exactly one option is selected,
  # and the answer that is saved is the second pick.
  test "going back and picking again leaves one pick and saves the new one" do
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: "ident!back-test", extra: { raw_info: {} })
    visit "/onboarding/age"
    skip_welcome
    find("label.choice", text: "I'm a teen").click
    assert_current_path "/onboarding/prize"
    find("label.choice", match: :first).click
    assert_current_path "/onboarding/made"
    find("label.choice", text: "A few times").click
    assert_current_path "/onboarding/coding_when"
    find("label.choice", text: "After school").click
    assert_current_path "/onboarding/schedule"
    page.go_back
    assert_current_path "/onboarding/coding_when"
    assert_selector "input[type=radio]:checked", count: 1, visible: :all
    assert_equal "after_school", find("input[type=radio]:checked", visible: :all).value

    find("label.choice", text: "In the morning").click
    assert_current_path "/onboarding/schedule"
    visit "/onboarding/coding_when"
    assert_selector "input[type=radio]:checked", count: 1, visible: :all
    assert_equal "morning", find("input[type=radio]:checked", visible: :all).value
  end
end
