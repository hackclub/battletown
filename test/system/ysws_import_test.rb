require "application_system_test_case"
require_relative "../support/hackatime_helper"
require_relative "../support/ysws_import_helper"

# The Crescent import in a real browser: the landing, sign-in, the choice, the pick, the prize, the pledge hold and the welcome coins; and the
# "start something new" path, which pays nothing.
class CrescentImportSystemTest < ApplicationSystemTestCase
  # The real clock cannot be pinned here (the browser would drop a cookie dated in the past), and the prize picker offers fewer prizes as the program end nears: give it an end date far enough away (the environment is restored after each test).
  setup { ENV["ONBOARDING_PROGRAM_ENDS_ON"] = "2028-12-31" }
  include HackatimeHelper
  include YswsImportHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:new_user)
    connect_hackatime(@user) # the pledge only finishes onboarding for someone with Hackatime linked
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid,
                                                                    extra: { raw_info: { "email" => @user.email, "name" => "Mira K" } })
    crescent_ships_for(@user.email, crescent_ship("rec1", title: "Pixel Garden", day: Date.new(2026, 11, 20), picture: true),
                       crescent_ship("rec2", title: "Tide Notes", day: Date.new(2026, 11, 2)))
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "signing in from /crescent, picking a project, holding the pledge and getting the welcome coins" do
    visit "/crescent"
    assert_selector ".lc-hero__lockup-logo[alt='Crescent']"
    assert_text "Crescent is ending. Keep building here.", normalize_ws: true # two lines on desktop
    click_button "Sign in with Hack Club"

    assert_current_path "/crescent/projects"
    assert_text "Hi! It looks like you're coming from Crescent!"
    click_on "Continue a project from Crescent"

    assert_current_path "/crescent/pick"
    assert_text "Awesome! Which project do you want to continue?"
    assert_selector "button.ysws-ship", count: 2
    assert_equal "Pixel Garden", all("button.ysws-ship").first.text.lines.first.strip # newest first
    all("button.ysws-ship").first.click

    assert_current_path "/onboarding/prize"
    find("label.choice", match: :first).click
    assert_current_path "/onboarding/motivation" # what brings them here comes right after the prize
    find("label.choice", match: :first).click
    assert_current_path "/onboarding/coding_when" # the daily coding time and goal come before the pledge on this path too
    find("label.choice", match: :first).click
    assert_current_path "/onboarding/schedule"
    click_on "Continue"
    assert_current_path "/crescent/rules"
    assert_text "I'll keep building Pixel Garden."
    button = find(".pledge__hold")
    page.driver.browser.action.click_and_hold(button.native).pause(duration: 1.8).release.perform

    assert_current_path "/crescent/welcome"
    assert_text "Welcome to Battletown, Mira"
    assert_text "+5"
    assert_text "One time, for joining from Crescent."
    click_on "Continue"
    assert_current_path "/dashboard", wait: 10

    assert_equal [ "Pixel Garden" ], @user.projects.where(active: true).map(&:name)
    assert_equal 2, @user.projects.count
    assert_equal 1, CoinTransaction.where(user: @user, kind: "ysws_import").count
    assert_not_nil @user.reload.pace_minutes
  end

  test "starting something new goes to the normal questions and pays no bonus" do
    visit "/crescent"
    click_button "Sign in with Hack Club"
    assert_current_path "/crescent/projects"
    click_on "Start something new"

    assert_no_current_path %r{/crescent}
    assert_current_path %r{/onboarding}
    assert_equal 0, CoinTransaction.where(user: @user, kind: "ysws_import").count
    assert_nil @user.reload.onboarded_at
  end
end
