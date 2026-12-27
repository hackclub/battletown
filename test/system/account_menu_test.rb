require "application_system_test_case"

# The settings gear menu (top right of the dashboard, and of the Armoury) in a real browser: open and close with the mouse and the keyboard,
# what the screen reader is told, and Sign out. The markup is covered by test/integration/site_nav_test.rb.
class AccountMenuSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:onboarded)
    @user.update!(profile_name: "Maya")
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    sign_in_through_alert # the gear is in the corner of the dashboard
    @user.update!(slack_id: "UMAYA0000001") # Slack linked (signing in leaves it blank): the Join Slack item only shows while it is not, and it would be one more item below
    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())") # the welcome pop-ups open over it
    # The controller sets aria-expanded when it connects. A key pressed before that opens the <details> natively but never moves focus in,
    # so wait for it before any test presses a key (on a slow CI runner the script can still be starting when the page looks ready).
    assert_selector ".account-menu__button[aria-expanded='false']"
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  # The dashboard's gear: Projects (where the active project is switched and edited), Settings, Sign out.
  ITEMS = [ "Projects", "Settings", "Sign out" ].freeze

  def button = find("summary[aria-label='Settings and account menu']")

  def menu_open? = page.evaluate_script("document.querySelector('.account-menu').open")

  def focused_text = page.evaluate_script("document.activeElement.textContent.trim()")

  # Focus moves in a task after the key press (the details element's toggle event), so look for a moment rather than once.
  def assert_focus(text, message = nil)
    wait_until("#{message || "focus"}: expected #{text.inspect}, got #{focused_text.inspect}", wait: 10) { focused_text == text }
  end

  def press(key) = page.driver.browser.action.send_keys(key).perform

  test "the button is a round gear at the top right of the stage, named for what it is, and starts closed" do
    assert_selector ".account-menu__button[aria-expanded='false']"
    assert_equal "menu", button["aria-haspopup"]
    assert_not menu_open?
    assert_no_selector ".account-menu__panel", visible: :visible
    box = page.evaluate_script("(() => { const r = document.querySelector('.account-menu__button').getBoundingClientRect(); const c = document.querySelector('.stage').getBoundingClientRect(); return [r.right, r.width, r.height, c.right]; })()")
    assert_in_delta box[0], box[3], 40, "at the right end of the stage"
    assert_in_delta box[1], box[2], 0.5, "square, so round"
  end

  test "a click opens it, shows Settings and Sign out, and a second click closes it" do
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    assert_selector ".account-menu__button[aria-expanded='true']"
    assert_no_selector ".account-menu__panel a", text: "Profile"
    assert_selector ".account-menu__panel a", text: "Settings"
    assert_selector ".account-menu__panel button", text: "Sign out"
    assert_selector ".account-menu__name", text: "Maya"
    button.click
    assert_no_selector ".account-menu__panel", visible: :visible
    assert_selector ".account-menu__button[aria-expanded='false']"
  end

  test "an admin clicks Admin in the menu and lands on the admin dashboard" do
    original = ENV["ADMIN_HCA_UIDS"]
    ENV["ADMIN_HCA_UIDS"] = @user.hca_uid
    begin
      visit dashboard_path
      page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
      # Safari does not focus a link on mousedown: focus goes to <main> (the nearest focusable parent) and the menu used to close under
      # the pointer before the click. Chrome focuses the link, so do what Safari does here.
      page.execute_script("document.addEventListener('mousedown', (event) => { if (event.target.closest('.account-menu__panel')) { event.preventDefault(); document.getElementById('main').focus() } }, true)")
      button.click
      within(".account-menu__panel") { click_link "Admin" }
      assert_current_path admin_root_path
      assert_selector "h1", text: /admin/i
    ensure
      original.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = original
    end
  end

  test "Join Hack Club's Slack is an item only while Slack is not linked" do
    button.click
    assert_no_selector ".account-menu__panel a", text: "Join Hack Club's Slack"
    @user.update!(slack_id: nil)
    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    button.click
    assert_selector ".account-menu__panel a[href='https://slack.hackclub.com'][target=_blank]", text: "Join Hack Club's Slack"
  end

  test "a click outside closes it" do
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    find("main").click(x: 5, y: 5)
    assert_no_selector ".account-menu__panel", visible: :visible
    assert_selector ".account-menu__button[aria-expanded='false']"
  end

  test "Enter and Space open it and land on the first item; Escape closes it and puts focus back on the button" do
    button.send_keys(:enter)
    assert_selector ".account-menu__panel", visible: :visible
    assert_selector ".account-menu__button[aria-expanded='true']"
    assert_focus ITEMS.first, "a keyboard open moves into the menu"
    press(:escape)
    assert_no_selector ".account-menu__panel", visible: :visible
    assert_selector ".account-menu__button[aria-expanded='false']"
    assert page.evaluate_script("document.activeElement === document.querySelector('.account-menu__button')")

    button.send_keys(:space)
    assert_selector ".account-menu__panel", visible: :visible
    assert_focus ITEMS.first
    press(:arrow_down)
    assert_equal ITEMS.second, focused_text
    # Escape from an item closes it too, and focus goes back to the button.
    press(:escape)
    assert_no_selector ".account-menu__panel", visible: :visible
    assert page.evaluate_script("document.activeElement === document.querySelector('.account-menu__button')")
  end

  test "Enter on Sign out signs out, as Space does" do
    button.send_keys(:enter)
    assert_focus ITEMS.first
    press(:arrow_up) # from the first item, wraps to Sign out
    assert_focus "Sign out"
    press(:enter)
    # The form is sent and the signed-out page loads: more than Capybara's default wait on a loaded runner.
    assert_no_selector ".account-menu", wait: 10
  end

  test "a mouse click opens it without moving focus into it" do
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    assert_not_equal ITEMS.first, focused_text
  end

  test "Tab walks the items in order, and tabbing out of the menu closes it; the arrow keys, Home and End move between items" do
    button.send_keys(:enter)
    assert_focus ITEMS.first
    ITEMS.drop(1).each do |item|
      press(:tab)
      assert_equal item, focused_text
    end
    press(:arrow_down)
    assert_equal ITEMS.first, focused_text, "wraps round"
    press(:arrow_up)
    assert_equal "Sign out", focused_text
    press(:home)
    assert_equal ITEMS.first, focused_text
    press(:end)
    assert_equal "Sign out", focused_text
    press(:tab)
    assert_no_selector ".account-menu__panel", visible: :visible
    assert_selector ".account-menu__button[aria-expanded='false']"
  end

  test "Shift+Tab off the button closes the menu too" do
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    button.send_keys([ :shift, :tab ])
    assert_no_selector ".account-menu__panel", visible: :visible
  end

  test "ArrowDown on the closed button opens it and lands on the first item; ArrowUp lands on Sign out" do
    button.send_keys(:arrow_down)
    assert_selector ".account-menu__panel", visible: :visible
    assert_focus ITEMS.first
    press(:escape)
    assert_no_selector ".account-menu__panel", visible: :visible
    button.send_keys(:arrow_up)
    assert_selector ".account-menu__panel", visible: :visible
    assert_focus "Sign out"
  end

  test "the page behind is not dimmed while the gear menu is open (the menu lives inside the page)" do
    opacity = "parseFloat(getComputedStyle(document.querySelector('main')).opacity)"
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    assert_equal 1.0, page.evaluate_script(opacity)
  end

  test "Sign out ends the session and the page goes back to the signed-out one" do
    button.click
    click_button "Sign out"
    # Wait until the sign-out request has finished and the signed-out page is up; visiting at once could race it in CI.
    assert_current_path root_path
    assert_no_selector ".account-menu"
    visit dashboard_path
    assert_current_path root_path
  end

  test "the menu stays on screen at a phone's width, with no sideways scroll" do
    page.driver.browser.manage.window.resize_to(390, 800)
    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    button.click
    assert_selector ".account-menu__panel", visible: :visible
    rect = page.evaluate_script("(() => { const p = document.querySelector('.account-menu__panel').getBoundingClientRect(); return [p.left, p.right, innerWidth, document.documentElement.scrollWidth]; })()")
    assert_operator rect[0], :>=, 0
    assert_operator rect[1], :<=, rect[2]
    assert_operator rect[3], :<=, rect[2], "no sideways scroll"
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end
end
