require "application_system_test_case"

# The header's account menu (the round picture at the top right) in a real browser: open and close with the mouse and the keyboard,
# what the screen reader is told, and Sign out. The markup is covered by test/integration/header_nav_test.rb.
class AccountMenuSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:onboarded)
    @user.update!(profile_name: "Maya")
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit dashboard_path # signed out: sent home with a "sign in to continue" notice and a Sign in button in the header
    click_button "Sign in"
    assert_current_path dashboard_path
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def button = find("summary[aria-label='Your account menu']")

  def menu_open? = page.evaluate_script("document.querySelector('.account-menu').open")

  def focused_text = page.evaluate_script("document.activeElement.textContent.trim()")

  # Focus moves in a task after the key press (the details element's toggle event), so look for a moment rather than once.
  def assert_focus(text, message = nil)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    sleep 0.05 until focused_text == text || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    assert_equal text, focused_text, message
  end

  def press(key) = page.driver.browser.action.send_keys(key).perform

  test "the button is a round picture at the top right, named for what it is, and starts closed" do
    assert_equal "false", button["aria-expanded"]
    assert_equal "menu", button["aria-haspopup"]
    assert_not menu_open?
    assert_no_selector ".account-menu__panel", visible: :visible
    box = page.evaluate_script("(() => { const r = document.querySelector('.account-menu__button').getBoundingClientRect(); const c = document.querySelector('.site-header__inner').getBoundingClientRect(); return [r.right, r.width, r.height, c.right]; })()")
    assert_in_delta box[0], box[3], 20, "at the right end of the header"
    assert_in_delta box[1], box[2], 0.5, "square, so round"
  end

  test "a click opens it, shows Profile, Settings and Sign out, and a second click closes it" do
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    assert_equal "true", button["aria-expanded"]
    assert_selector ".account-menu__panel a", text: "Profile"
    assert_selector ".account-menu__panel a", text: "Settings"
    assert_selector ".account-menu__panel button", text: "Sign out"
    assert_selector ".account-menu__name", text: "Maya"
    button.click
    assert_no_selector ".account-menu__panel", visible: :visible
    assert_equal "false", button["aria-expanded"]
  end

  test "a click outside closes it" do
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    find("main").click(x: 5, y: 5)
    assert_no_selector ".account-menu__panel", visible: :visible
    assert_equal "false", button["aria-expanded"]
  end

  test "Enter and Space open it and land on Profile; Escape closes it and puts focus back on the button" do
    button.send_keys(:enter)
    assert_selector ".account-menu__panel", visible: :visible
    assert_equal "true", button["aria-expanded"]
    assert_focus "Profile", "a keyboard open moves into the menu"
    press(:escape)
    assert_no_selector ".account-menu__panel", visible: :visible
    assert_equal "false", button["aria-expanded"]
    assert page.evaluate_script("document.activeElement === document.querySelector('.account-menu__button')")

    button.send_keys(:space)
    assert_selector ".account-menu__panel", visible: :visible
    assert_focus "Profile"
    press(:arrow_down)
    assert_equal "Settings", focused_text
    # Escape from an item closes it too, and focus goes back to the button.
    press(:escape)
    assert_no_selector ".account-menu__panel", visible: :visible
    assert page.evaluate_script("document.activeElement === document.querySelector('.account-menu__button')")
  end

  test "Enter on Sign out signs out, as Space does" do
    button.send_keys(:enter)
    assert_focus "Profile"
    press(:arrow_up) # from Profile, wraps to Sign out
    assert_equal "Sign out", focused_text
    press(:enter)
    assert_no_selector ".account-menu"
  end

  test "a mouse click opens it without moving focus into it" do
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    assert_not_equal "Profile", focused_text
  end

  test "Tab walks Profile, Settings, Sign out, and tabbing out of the menu closes it; the arrow keys, Home and End move between items" do
    button.send_keys(:enter)
    assert_focus "Profile"
    press(:tab)
    assert_equal "Settings", focused_text
    press(:arrow_down)
    assert_equal "Sign out", focused_text
    press(:arrow_down)
    assert_equal "Profile", focused_text, "wraps round"
    press(:arrow_up)
    assert_equal "Sign out", focused_text
    press(:home)
    assert_equal "Profile", focused_text
    press(:end)
    assert_equal "Sign out", focused_text
    press(:tab)
    assert_no_selector ".account-menu__panel", visible: :visible
    assert_equal "false", button["aria-expanded"]
  end

  test "Shift+Tab off the button closes the menu too" do
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    button.send_keys([ :shift, :tab ])
    assert_no_selector ".account-menu__panel", visible: :visible
  end

  test "ArrowDown on the closed button opens it and lands on Profile; ArrowUp lands on Sign out" do
    button.send_keys(:arrow_down)
    assert_selector ".account-menu__panel", visible: :visible
    assert_focus "Profile"
    press(:escape)
    assert_no_selector ".account-menu__panel", visible: :visible
    button.send_keys(:arrow_up)
    assert_selector ".account-menu__panel", visible: :visible
    assert_focus "Sign out"
  end

  test "the button carries a down-arrow badge that says it is a menu, and the page behind is dimmed while it is open" do
    badge = "(() => { const s = getComputedStyle(document.querySelector('.account-menu__button'), '::after'); return [s.content, s.width, s.backgroundColor]; })()"
    content, width, = page.evaluate_script(badge)
    assert_equal '""', content
    assert_operator width.to_f, :>=, 16
    opacity = "parseFloat(getComputedStyle(document.querySelector('main')).opacity)"
    assert_equal 1.0, page.evaluate_script(opacity)
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    assert_operator page.evaluate_script(opacity), :<, 0.6, "the page is dimmed behind the open menu"
    button.click
    assert_no_selector ".account-menu__panel", visible: :visible
    assert_equal 1.0, page.evaluate_script(opacity)
  end

  test "choosing Profile goes to your page and the menu is closed there" do
    button.click
    click_link "Profile"
    assert_current_path player_path(@user.public_slug)
    assert_no_selector ".account-menu__panel", visible: :visible
    assert_equal "page", button["aria-current"]
  end

  test "Sign out ends the session and the header goes back to the signed-out one" do
    button.click
    click_button "Sign out"
    assert_no_selector ".account-menu"
    visit dashboard_path
    assert_current_path root_path
  end

  test "the menu stays on screen at a phone's width, and the picture stays at the right of the one header row" do
    page.driver.browser.manage.window.resize_to(390, 800)
    visit dashboard_path
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    rect = page.evaluate_script("(() => { const p = document.querySelector('.account-menu__panel').getBoundingClientRect(); return [p.left, p.right, innerWidth, document.documentElement.scrollWidth]; })()")
    assert_operator rect[0], :>=, 0
    assert_operator rect[1], :<=, rect[2]
    assert_operator rect[3], :<=, rect[2], "no sideways scroll"
    tops = page.evaluate_script("['.site-header__brand', '.site-header__nav a:first-child', '.site-header__nav a:last-child', '.account-menu__button'].map((s) => Math.round(document.querySelector(s).getBoundingClientRect().top))")
    assert_equal 1, tops.map { |top| top / 12 }.uniq.size, "brand, links and picture share one row: #{tops}"
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end
end
