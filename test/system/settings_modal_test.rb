require "application_system_test_case"

# Settings as a pop-up in a real browser: opened from the gear menu on the dashboard, saved without leaving it, closed with Escape (focus goes back to
# the gear). The markup and the controllers' answers are covered by test/integration/settings_modal_test.rb.
class SettingsModalSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:onboarded)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit dashboard_path
    click_sign_in_in_alert
    assert_current_path dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())") # the welcome pop-ups open over it
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def gear = find("summary[aria-label='Settings and account menu']")

  test "the gear's Settings item opens the pop-up over the dashboard, a save says Saved and stays, and Escape puts focus back on the gear" do
    gear.click
    click_link "Settings"
    assert_selector "dialog.modal--settings[open] h2#settings-title", text: "Settings"
    assert_selector "dialog.modal--settings #notifications-heading", text: "Notifications"
    assert_no_selector "dialog.modal--settings #hackatime-heading"
    assert_selector "dialog.modal--settings #profile-heading", text: "Profile"
    assert_current_path dashboard_path

    within("dialog.modal--settings") do
      find("#notifications input[type=checkbox]", match: :first, visible: :all).click
      click_button "Save notification settings"
      assert_selector "#notifications .settings-saved", text: "Saved"
    end
    assert_current_path dashboard_path

    page.driver.browser.action.send_keys(:escape).perform
    assert_no_selector "dialog.modal--settings[open]"
    assert_equal "SUMMARY", page.evaluate_script("document.activeElement.tagName")
  end

  test "the daily reminder time is changed from the pop-up: it says Saved, and the pop-up opened again after a reload shows the new time" do
    gear.click
    click_link "Settings"
    within("dialog.modal--settings") do
      assert_field "Daily reminder time", with: "18:30"
      # A Time, so Capybara sets the native time field's value (typing "21:45" into it depends on the browser's 12/24-hour locale).
      fill_in "Daily reminder time", with: Time.utc(2026, 1, 1, 21, 45)
      click_button "Save notification settings"
      assert_selector "#notifications .settings-saved", text: "Saved"
      assert_field "Daily reminder time", with: "21:45"
    end
    assert_current_path dashboard_path
    assert_equal "21:45", @user.reload.coding_time

    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    gear.click
    click_link "Settings"
    within("dialog.modal--settings") { assert_field "Daily reminder time", with: "21:45" }
  end

  # Counts the Turbo fetches made for the pop-up's frame from now on (the preload's and a click's alike).
  COUNT_FRAME_FETCHES = <<~JS.freeze
    window.settingsFrameFetches = 0
    document.addEventListener("turbo:before-fetch-request", (event) => { if (event.target.id === "settings") window.settingsFrameFetches++ })
  JS

  test "Settings is fetched in the background after the dashboard has loaded, opens with no request, and after a save the next open shows it" do
    assert_selector "dialog.modal--settings:not([open]) turbo-frame#settings[complete] #notifications-heading", visible: :all, wait: 10
    started_after_load = page.evaluate_script(<<~JS)
      (() => {
        const load = performance.getEntriesByType("navigation")[0].loadEventEnd
        return performance.getEntriesByType("resource").filter((entry) => new URL(entry.name).pathname === "/settings").map((entry) => entry.startTime >= load)
      })()
    JS
    assert_equal [ true ], started_after_load, "one background request, started after the page's load event"
    page.execute_script(COUNT_FRAME_FETCHES)

    gear.click
    click_link "Settings"
    assert_selector "dialog.modal--settings[open] #notifications-heading", text: "Notifications", wait: 0.5
    assert_equal 0, page.evaluate_script("window.settingsFrameFetches"), "the click shows the copy already there"
    within("dialog.modal--settings") do
      fill_in "Daily reminder time", with: Time.utc(2026, 1, 1, 7, 15)
      click_button "Save notification settings"
      assert_selector "#notifications .settings-saved", text: "Saved"
    end
    page.driver.browser.action.send_keys(:escape).perform
    assert_no_selector "dialog.modal--settings[open]"
    assert_equal "SUMMARY", page.evaluate_script("document.activeElement.tagName")

    gear.click # reaching for the gear fetches it again: the copy went when the pop-up closed
    click_link "Settings"
    within("dialog.modal--settings[open]") { assert_field "Daily reminder time", with: "07:15" }
  end
end
