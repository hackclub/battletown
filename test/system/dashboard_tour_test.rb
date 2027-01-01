require "application_system_test_case"
require_relative "../support/bosses_helper"
require_relative "../support/hackatime_helper"
require_relative "../support/ships_test_support"

# The dashboard tour (coach marks, flag `dashboard_tour`) in a real browser: it starts by itself on the first visit, the bubble walks Next through to Done and
# stays inside the window, Done and Skip and Escape each end it and remember that it was seen, it waits for a pop-up that is open, and the gear menu's Tour
# item replays it. The markup is covered by test/integration/dashboard_tour_test.rb.
class DashboardTourSystemTest < ApplicationSystemTestCase
  include BossesHelper
  include HackatimeHelper
  include ShipsTestSupport

  setup do
    Flipper.enable(:dashboard_tour)
    Flipper.enable(:earning_boosts)
    @user = users(:onboarded)
    @user.update!(prize_key: nil, pace_minutes: 120, coding_days: 127, coding_time: "18:00", time_zone: "UTC", guide_choice: "own")
    make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000) unless Boss.live.exists?
    Order.create!(user: @user, prize_key: "signup_sticker", prize_name: "Free sticker", coins: 0, kind: "signup_sticker", idempotency_key: "sys-claim-#{@user.id}")
    make_project(@user)
    connect_hackatime(@user) # the goal bar shows while Hackatime is connected and the project is short of a ship
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    sign_in_through_alert
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())") # a pop-up that opened by itself: closing it lets the tour start
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def bubble = find(".tour__bubble", visible: :visible, wait: 10)

  def bubble_text = find(".tour__text", visible: :visible).text

  # Where the bubble and its ring are, in window coordinates, against the window's size.
  def geometry
    page.evaluate_script(<<~JS)
      (() => {
        const box = (selector) => { const r = document.querySelector(selector).getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom } }
        return { bubble: box(".tour__bubble"), ring: box(".tour__ring"), width: document.documentElement.clientWidth, height: window.innerHeight }
      })()
    JS
  end

  def assert_bubble_inside_window
    box = geometry
    bubble = box.fetch("bubble")
    assert_operator bubble["left"], :>=, 0
    assert_operator bubble["top"], :>=, 0
    assert_operator bubble["right"], :<=, box["width"]
    assert_operator bubble["bottom"], :<=, box["height"]
  end

  def walk_to_the_end
    guard = 0
    until find(".tour__next", visible: :visible).text == "Done"
      assert_bubble_inside_window
      find(".tour__next").click
      guard += 1
      flunk "the tour never reached Done" if guard > 8
    end
    assert_bubble_inside_window
    find(".tour__next").click
  end

  def seen? = @user.reload.dashboard_tour_seen_at.present?

  test "it starts by itself, Next walks the stops to Done, and Done remembers it was seen" do
    bubble
    assert_match(/\A1 of \d+\z/, find(".tour__count").text)
    assert_match(/\ACode to fill today's bar\./, bubble_text)
    assert_equal "Next", find(".tour__next").text
    assert_equal "Skip", find(".tour__skip").text
    assert_equal find(".tour__next").native, page.driver.browser.switch_to.active_element, "focus is on Next at each stop"
    assert_not seen?
    walk_to_the_end
    assert_no_selector ".tour__bubble", visible: :visible
    assert_no_selector ".tour__ring", visible: :visible
    wait_until("the seen-endpoint was called") { seen? }
  end

  test "the stops come in order: the bar, the boss, then the coin tag and plate" do
    bubble
    texts = []
    loop do
      texts << bubble_text
      break if find(".tour__next").text == "Done"
      find(".tour__next").click
      sleep 0.1
    end
    assert_equal "Code to fill today's bar. At each commit mark, commit; repeat until your daily goal, then commit and ship.", texts.first
    assert_equal "Hours you ship hit the boss.", texts[1]
    assert_equal "Code every day to keep your streak.", texts.fetch(-2)
    assert_equal "The rules are in How it works, in this menu, any time.", texts.last
  end

  test "Skip ends it and counts as seen" do
    bubble
    find(".tour__skip").click
    assert_no_selector ".tour__bubble", visible: :visible
    wait_until("seen") { seen? }
  end

  test "Escape ends it and counts as seen" do
    bubble
    page.driver.browser.action.send_keys(:escape).perform
    assert_no_selector ".tour__bubble", visible: :visible
    wait_until("seen") { seen? }
  end

  test "it does not start by itself once seen, and the gear menu's Tour item plays it again" do
    @user.update_columns(dashboard_tour_seen_at: Time.current)
    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    sleep 2
    assert_no_selector ".tour__bubble", visible: :visible
    find("summary[aria-label='Settings and account menu']").click
    click_button "Tour"
    assert_match(/\ACode to fill today's bar\./, bubble_text)
    assert_no_selector ".account-menu__panel", visible: :visible
    find(".tour__skip").click
    assert_no_selector ".tour__bubble", visible: :visible
  end

  test "it waits while a pop-up is open and starts once that closes" do
    @user.update_columns(dashboard_tour_seen_at: nil)
    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    assert_selector ".tour__bubble", visible: :visible, wait: 10
    find(".tour__skip").click
    # Skip saves "seen" in the background: wait for it to land, or it can land after the reset below and the next visit would not start the tour.
    Timeout.timeout(10) { sleep 0.1 until @user.reload.dashboard_tour_seen_at }
    @user.update_columns(dashboard_tour_seen_at: nil)
    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    page.execute_script("const dialog = document.createElement('dialog'); dialog.id = 'test-popup'; dialog.textContent = 'Hello'; document.body.append(dialog); dialog.showModal()")
    sleep 2
    assert_no_selector ".tour__bubble", visible: :visible
    # Close every pop-up, not only the test one: on a slow machine the guide or sticker pop-up can open by itself after the close above, and the tour
    # rightly waits for it too.
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    assert_selector ".tour__bubble", visible: :visible, wait: 10
  end

  test "at 390x844 the bubble stays inside the window at every stop" do
    resize_viewport_to(390, 844)
    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    bubble
    walk_to_the_end
    assert_no_selector ".tour__bubble", visible: :visible
  end
end
