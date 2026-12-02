require "application_system_test_case"

# Settings as a pop-up in a real browser: opened from the gear menu on the dashboard, saved without leaving it, closed with Escape (focus goes back to
# the gear). The markup and the controllers' answers are covered by test/integration/settings_modal_test.rb.
class SettingsModalSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:onboarded)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit dashboard_path
    click_button "Sign in"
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
    assert_selector "dialog.modal--settings #hackatime-heading", text: "Hackatime"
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
end
