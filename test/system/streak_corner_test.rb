require "application_system_test_case"
require_relative "../support/bosses_helper"

# The dashboard's streak corner (dashboard/_corner, dashboard/_streak) and its "Change goal" pop-up (dashboard/_goal_dialog) in a real browser: the page never
# scrolls on a phone whatever the corner says, a save from the pop-up brings the corner up to date when it closes and gives focus back to the new Change goal
# link, and a save still on its way when the pop-up is closed does the same when its answer arrives. The markup and the controller's answers are covered by
# test/integration/dashboard_test.rb and test/integration/daily_goals_test.rb.
class StreakCornerSystemTest < ApplicationSystemTestCase
  include BossesHelper

  # Turbo's pausable request: every form submission waits 1.5 seconds before it is sent.
  HOLD_FORM_SUBMISSIONS = <<~JS.freeze
    document.addEventListener("turbo:before-fetch-request", (event) => {
      if ((event.detail.fetchOptions.method || "GET").toUpperCase() === "GET") return
      event.preventDefault()
      setTimeout(() => event.detail.resume(), 1500)
    })
  JS

  # The corner in each state, with its longest phone line.
  STATES = {
    "no streak yet" => { past: [], today: 60 }, # a minute today: with no Hackatime connection and nothing coded the corner shows nothing at all
    "mid-streak, today not reached" => { past: [ 1, 2, 3 ], today: 420 },
    "today reached" => { past: [ 1, 2, 3 ], today: 1260 },
    "after a freeze day (or late, with no freeze left)" => { past: [ 2, 3, 4 ], today: 0 },
    "just broken" => { past: [ 3, 4, 5 ], today: 0 },
    "a goal saved for tomorrow" => { past: [ 1, 2, 3 ], today: 420, goal: 45 }
  }.freeze

  setup do
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000) unless Boss.live.exists?
    Order.create!(user: @user, prize_key: "signup_sticker", prize_name: "Free sticker", coins: 0, kind: "signup_sticker", idempotency_key: "sys-claim-#{@user.id}")
    streak_state!(STATES.fetch("mid-streak, today not reached"))
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit dashboard_path
    click_button "Sign in"
    assert_current_path dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())") # the welcome pop-ups open over it
  end

  teardown do
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride") if @viewport_overridden
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  # Days settle when the dashboard is opened, and a settled day never changes: each state starts from no rows at all.
  def streak_state!(state)
    HourEntry.where(user_id: @user.id).delete_all
    DailyResult.where(user_id: @user.id).delete_all
    DailyGoal.where(user_id: @user.id).delete_all
    state[:past].each { |back| HourEntry.create!(user: @user, local_date: @today - back, seconds: 1500, source: "manual", note: "streak", idempotency_key: "sys-#{back}-#{SecureRandom.hex(3)}") }
    HourEntry.create!(user: @user, local_date: @today, seconds: state[:today], source: "manual", note: "streak", idempotency_key: "sys-today-#{SecureRandom.hex(3)}") if state[:today].positive?
    Game::DailyGoals.change(@user, state[:goal]) if state[:goal]
  end

  # The page itself (the viewport) exactly width x height, whatever the browser's own frame takes: Chrome's device metrics override (DevTools), cleared in
  # teardown. Resizing the window instead leaves the viewport short by the frame, and the second resize is not always applied before it is read.
  def viewport!(width, height)
    page.driver.browser.manage.window.resize_to(width, height + 200)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: height, deviceScaleFactor: 1, mobile: false)
    @viewport_overridden = true
    assert_equal [ width, height ], page.evaluate_script("[window.innerWidth, window.innerHeight]"), "the viewport is the phone's"
  end

  def focused = page.evaluate_script("[document.activeElement.tagName, document.activeElement.className].join(' ')")

  # Focus moves after a render, so look for a moment rather than once.
  def assert_focus(pattern, message = nil)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
    sleep 0.05 until focused.match?(pattern) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    assert_match pattern, focused, message
  end

  test "at 390x844 the page never scrolls, whatever the streak corner says" do
    viewport!(390, 844)
    STATES.each do |name, state|
      streak_state!(state)
      visit dashboard_path
      assert_selector "[data-testid=streak-card]"
      assert_selector ".streak-card__note--upcoming", text: "Tomorrow: 45 min." if state[:goal]
      sizes = page.evaluate_script("({ scroll: document.documentElement.scrollHeight, client: document.documentElement.clientHeight, " \
                                   "wide: document.documentElement.scrollWidth - document.documentElement.clientWidth })")
      assert_operator sizes["scroll"], :<=, sizes["client"], "#{name}: the page is #{sizes["scroll"] - sizes["client"]}px taller than the window"
      assert_operator sizes["wide"], :<=, 0, "#{name}: no sideways scrolling"
    end
  end

  test "Change goal opens the pop-up, a quick choice saves it for tomorrow, and closing it brings the corner up to date with focus back on Change goal" do
    page.driver.browser.manage.window.resize_to(1440, 900)
    visit dashboard_path
    click_on "Change goal"
    assert_selector "dialog.modal--goal[open] h2#goal-dialog-title", text: "Your daily goal"
    within("dialog.modal--goal") do
      click_on "30 min"
      assert_selector ".settings-saved", text: "From tomorrow your goal is 30 min a day."
      assert_selector ".goal-form__lead", text: "Today's goal: 60 min. From tomorrow: 30 min."
      find("button[aria-label='Close your daily goal']").click
    end
    assert_no_selector "dialog.modal--goal[open]"
    assert_selector "[data-testid=streak-card] .streak-card__note", text: "From tomorrow your goal is 30 min a day."
    assert_focus(/\AA streak-card__change\b/, "after the page behind is refreshed, focus is on the new page's Change goal link, not lost to the body")
    page.send_keys(:enter)
    assert_selector "dialog.modal--goal[open] .goal-form__lead", text: "From tomorrow: 30 min.", wait: 5
  end

  test "closing the pop-up while a save is still on its way brings the corner up to date when the answer arrives" do
    page.driver.browser.manage.window.resize_to(1440, 900)
    visit dashboard_path
    click_on "Change goal"
    assert_selector "dialog.modal--goal[open] .goal-form"
    page.execute_script(HOLD_FORM_SUBMISSIONS)
    within("dialog.modal--goal") { click_on "120 min" }
    find("dialog.modal--goal button[aria-label='Close your daily goal']").click
    assert_no_selector "dialog.modal--goal[open]"
    assert_no_selector ".streak-card__note--upcoming" # nothing came back yet
    assert_selector "[data-testid=streak-card] .streak-card__note--upcoming", text: "From tomorrow your goal is 120 min a day.", wait: 6
    assert_equal 120, DailyGoal.find_by!(user_id: @user.id).personal_goal_minutes
    assert_no_selector "dialog.modal--goal[open]"
    assert_selector "dialog.modal--goal turbo-frame#daily_goal .modal__loading", visible: :all # the late answer did not stay in the closed pop-up
  end
end
