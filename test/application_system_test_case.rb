require "test_helper"

# Browser tests: `bin/rails test:system` (the CI `system-test` job). Not part of `bin/rails test`. They need Chrome
# and chromedriver, which GitHub's ubuntu-latest runners ship; locally install Chrome or Chromium.

# Capybara 3.40.0 (the latest release) resets a Chrome session with `Storage.clearDataForOrigin` for origin "*".
# Chrome 158 (on GitHub's runners since 2026-11-26) rejects that: "invalid argument: * is not a valid URL".
# Clear the cookies and local storage of the current page's origin instead. Drop this once Capybara ships a fix.
module ChromeResetWithoutWildcardOrigin
  def execute_cdp(cmd, params = {})
    return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

    super("Network.clearBrowserCookies")
  end
end
Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeResetWithoutWildcardOrigin)

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  # --mute-audio: the hold-to-redeem tests play real sound files, and headless Chrome still sends audio to the speakers of the machine running them.
  driven_by :selenium, using: :headless_chrome, screen_size: [ 1400, 1400 ] do |options|
    options.add_argument("--mute-audio")
  end

  # Capybara.reset_sessions! does not undo a window resize, so a test that ends at a phone's width would leave every test after it
  # in the same browser at that width (the account menu and project list tests failed on CI for this reason). Every test starts at desktop size.
  setup { page.driver.browser.manage.window.resize_to(1400, 1400) }

  # Chrome's console log is read once and then emptied, so a test that reads it for errors would otherwise be handed whatever the test before it
  # logged in the same browser (tutorial_guard's expected 422 turned up in boss_swap_test on some seeds). Every test starts with an empty log.
  setup { page.driver.browser.logs.get(:browser) if page.driver.browser.respond_to?(:logs) }

  # The free sticker's pop-up is "put away" for the rest of a browser session in sessionStorage once it is closed (modal_controller), and the reset
  # (ChromeResetWithoutWildcardOrigin) clears cookies only, so a test that closed it (the account menu tests do) would leave it away for whichever test ran next in the same
  # browser: project_modal_test's "opens by itself" failed on some seeds. Every test hands the next one a browser that has not seen the offer.
  teardown do
    page.execute_script("window.sessionStorage.clear()")
  rescue Selenium::WebDriver::Error::WebDriverError
    nil # no page to clear (the browser never loaded one, or it is gone)
  end

  # Press the Sign in button of the "sign in to continue" alert a signed-out visit was sent home with. The button is in the alert's toast: until the page's
  # scripts have run, the no-JavaScript card is held invisible for a second (toasts.css), then Notyf builds the toast and animates it in. On a loaded CI
  # runner that takes longer than Capybara's default wait, so wait for the button for much longer (it returns the moment the button is there).
  def click_sign_in_in_alert
    using_wait_time(15) { click_button "Sign in" }
  end

  # The welcome splash covers the first onboarding step; a click skips it.
  def skip_welcome
    find(".transition--welcome").click if page.has_css?(".transition--welcome", wait: 2)
    assert_no_selector ".transition"
  end
end
