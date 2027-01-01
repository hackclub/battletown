require "application_system_test_case"

# Smoke tests in a real browser: what request tests cannot see (assets served, importmap and Stimulus booting,
# a real form post through OmniAuth).
class LandingSystemTest < ApplicationSystemTestCase
  # The real clock cannot be pinned here (the browser would drop a cookie dated in the past), and the prize picker offers fewer prizes as the program end nears: give it an end date far enough away (the environment is restored after each test).
  setup { ENV["ONBOARDING_PROGRAM_ENDS_ON"] = "2028-12-31" }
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
    assert_selector ".lc-hero__tagline", text: /Make projects\s+Fight bosses\s+Get loot/
    assert_selector "h2", text: "How Battletown works", visible: :all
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
    fill_in "email", with: "system.test@example.com" # the hero's email box: stored as a lead, then the normal sign-up opens
    first(".hero button.cta").click

    assert_current_path "/onboarding/age"
    skip_welcome
    find("label.choice", text: "I'm a teen").click
    assert_current_path "/onboarding/prize"
    assert_equal 0, User.where(hca_uid: "ident!system-test").count # nothing is saved before sign-up

    find("label.choice", match: :first).click
    assert_current_path "/onboarding/motivation"
    find("label.choice", match: :first).click
    assert_current_path "/onboarding/coding_when"
    find("label.choice", text: "After school").click
    assert_current_path "/onboarding/schedule"
    # The browser's own zone is sent with the step; nothing is asked. The slider's Continue sends the step.
    find(".onboarding__actions button").click
    assert_current_path "/onboarding/signup"
    click_button "Sign up with Hack Club" # a plain click signs up (no hold since 2026-12-08)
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
    assert_current_path "/onboarding/motivation"
    find("label.choice", match: :first).click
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
