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

# Chrome 158's chromedriver reports an element whose document was replaced by a navigation as "unknown error: unhandled inspector error: Node with given
# id does not belong to the document" instead of a stale element reference, so Capybara's waiting finders gave up at once instead of looking again: on
# CI it hit tests across hold_redeem_test and shop_options_test, whose setup looked for the Sign in button while its click was still navigating.
module ChromeDetachedNodeIsStale
  def error
    ex = super
    return ex unless ex.is_a?(Selenium::WebDriver::Error::UnknownError) && ex.message.include?("does not belong to the document")

    Selenium::WebDriver::Error::StaleElementReferenceError.new(ex.message)
  end
end
Selenium::WebDriver::Remote::Response.prepend(ChromeDetachedNodeIsStale)

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  # --mute-audio: the hold-to-redeem tests play real sound files, and headless Chrome still sends audio to the speakers of the machine running them.
  # BackForwardCache off: the page a test leaves at Capybara's reset (about:blank) is unloaded, which cancels its requests, rather than kept alive in the
  # back-forward cache with a poll or a preload still on its way (see "Every test starts signed out" below).
  driven_by :selenium, using: :headless_chrome, screen_size: [ 1400, 1400 ] do |options|
    options.add_argument("--mute-audio")
    options.add_argument("--disable-features=BackForwardCache")
  end

  # Every test starts signed out. Capybara's reset clears the cookies first and only then waits for the server to finish the requests still on their way
  # (Session#reset!), so a poll or preload the test before left running was answered after the clear, and its Set-Cookie (the session cookie is sent
  # again on every answer: expire_after) signed the next test in: the CI screenshots of "Unable to find button 'Sign in'" (account_menu, settings_modal,
  # shop_options) and of single_choice's "rows differ in height: []" all show a signed-in dashboard.
  def sign_out_browser = page.driver.browser.execute_cdp("Network.clearBrowserCookies")

  setup { sign_out_browser }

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

  # Signs in the way a signed-out player does after a "sign in to continue" alert: the dashboard sends them home, where the alert's toast carries a Sign
  # in button (set OmniAuth.config.mock_auth[:hack_club] first). Signed out again right before the visit, as a session cookie answered late for the test
  # before (see sign_out_browser) skipped the alert and left no button to click. The address is waited for before any element is looked up, as looking
  # for the button while the click was still navigating raised chromedriver's "does not belong to the document" (see ChromeDetachedNodeIsStale).
  def sign_in_through_alert
    sign_out_browser
    visit dashboard_path
    click_sign_in_in_alert
    assert_current_path dashboard_path, wait: 10
    assert_no_button "Sign in"
  end

  # The page itself (the viewport) exactly width x height, through Chrome's device metrics override (DevTools): resizing the window sets the window, and
  # headless Chrome's viewport is not the window's size. Cleared after the test, as later tests in the same browser expect the default size.
  def resize_viewport_to(width, height)
    page.driver.browser.manage.window.resize_to(width, height + 200)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: height, deviceScaleFactor: 1, mobile: false)
    @device_metrics_overridden = true
    assert_equal [ width, height ], page.evaluate_script("[window.innerWidth, window.innerHeight]")
  end

  teardown { page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride") if @device_metrics_overridden }

  # Capybara's own waiting (the default wait unless given) for something only the page's script can tell: retries the block until it returns true.
  def wait_until(message, wait: Capybara.default_max_wait_time)
    page.document.synchronize(wait, errors: [ Capybara::ExpectationNotMet ]) { yield || raise(Capybara::ExpectationNotMet, message) }
  end

  # True once the web fonts are in and every element matching the selector (at least one) has the same box in two animation frames in a row, with no
  # CSS transition running on it.
  STABLE_LAYOUT = <<~JS.freeze
    (async (selector) => {
      await document.fonts.ready
      const elements = () => [...document.querySelectorAll(selector)]
      const boxes = () => JSON.stringify(elements().map((element) => { const r = element.getBoundingClientRect(); return [r.left, r.top, r.width, r.height] }))
      const frame = () => new Promise((resolve) => requestAnimationFrame(resolve))
      await frame()
      const before = boxes()
      await frame()
      const gliding = elements().some((element) => element.getAnimations().some((animation) => animation instanceof CSSTransition && animation.playState === "running"))
      return elements().length > 0 && !gliding && boxes() === before
    })(arguments[0])
  JS

  # Waits for the layout to settle before a measurement, so a box is not read half-way through a glide or before a late script or font moved it. Something
  # that never stops moving (an infinite animation) has to be held still first.
  def wait_for_stable_layout(selector, wait: 5)
    wait_until("#{selector} never held still (or is not on the page)", wait: wait) { page.evaluate_script(STABLE_LAYOUT, selector) }
  end
end
