require "application_system_test_case"
require_relative "../support/bosses_helper"
require_relative "../support/hackatime_helper"
require_relative "../support/ships_test_support"

# The daily goal bar (dashboard/_goal) with the 15-minute streak's mark, the streak multiplier chip on the coin tag, and the "Change goal" pop-up
# (onboarding's pace slider) in a real browser: at 390x844 nothing scrolls and the chip stays on the screen, clear of the gear, whatever the streak;
# changing the pace saves, closing brings the bar up to date and gives focus back to Change goal. The markup is covered by test/integration/dashboard_test.rb
# and test/integration/pace_goal_popup_test.rb.
class GoalBarSystemTest < ApplicationSystemTestCase
  include BossesHelper
  include HackatimeHelper
  include ShipsTestSupport

  STATES = {
    "no streak" => { past: [], today: 7 },
    "mid-streak, today not reached" => { past: [ 1, 2, 3 ], today: 7 },
    "today reached" => { past: [ 1, 2, 3 ], today: 20 },
    "after a freeze day" => { past: [ 2, 3, 4 ], today: 0 }
  }.freeze

  setup do
    Flipper.enable(:earning_boosts)
    @user = users(:onboarded)
    @user.update!(prize_key: nil, pace_minutes: 120, coding_days: 127, coding_time: "18:00", time_zone: "UTC")
    @today = Hours::Days.today(@user)
    make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000) unless Boss.live.exists?
    Order.create!(user: @user, prize_key: "signup_sticker", prize_name: "Free sticker", coins: 0, kind: "signup_sticker", idempotency_key: "sys-claim-#{@user.id}")
    make_project(@user)
    connect_hackatime(@user) # the bar shows while Hackatime is connected and the project is short of a ship
    streak_state!(STATES.fetch("mid-streak, today not reached"))
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    sign_in_through_alert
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
    # Past days count for the streak but not toward the project (no Hackatime project on them), so the project stays short of a ship and the band
    # shows the goal bar rather than the Ship button.
    state[:past].each { |back| code(@user, @today - back, 1500, hackatime: nil) }
    code(@user, @today, state[:today] * 60) if state[:today].positive?
  end

  # The page itself (the viewport) exactly width x height: Chrome's device metrics override (DevTools), cleared in teardown.
  def viewport!(width, height)
    page.driver.browser.manage.window.resize_to(width, height + 200)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: height, deviceScaleFactor: 1, mobile: false)
    @viewport_overridden = true
    assert_equal [ width, height ], page.evaluate_script("[window.innerWidth, window.innerHeight]")
  end

  def focused = page.evaluate_script("[document.activeElement.tagName, document.activeElement.className].join(' ')")

  def assert_focus(pattern, message = nil)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
    sleep 0.05 until focused.match?(pattern) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    assert_match pattern, focused, message
  end

  test "at 390x844 the page never scrolls and the boost card stays on the screen, clear of the gear, whatever the streak" do
    viewport!(390, 844)
    STATES.each do |name, state|
      streak_state!(state)
      visit dashboard_path
      assert_selector "#dash-goal .goal-streak-mark.is-marked", visible: :all
      sizes = page.evaluate_script(<<~JS)
        (() => {
          const box = (selector) => { const el = document.querySelector(selector); if (!el) return null; const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom } }
          const root = document.documentElement
          return { scroll: root.scrollHeight, client: root.clientHeight, wide: root.scrollWidth - root.clientWidth,
                   chip: box("[data-testid=boost-card]"), gear: box(".account-menu__button--gear") }
        })()
      JS
      assert_operator sizes["scroll"], :<=, sizes["client"], "#{name}: the page is #{sizes["scroll"] - sizes["client"]}px taller than the window"
      assert_operator sizes["wide"], :<=, 0, "#{name}: no sideways scrolling"
      chip = sizes["chip"]
      next unless chip

      assert_operator chip["left"], :>=, 0, "#{name}: the card is on the screen"
      assert_operator chip["right"], :<=, 390, "#{name}: the card is on the screen"
      gear = sizes["gear"]
      apart = chip["right"] <= gear["left"] || gear["right"] <= chip["left"] || chip["bottom"] <= gear["top"] || gear["bottom"] <= chip["top"]
      assert apart, "#{name}: the card covers the gear"
    end
  end

  test "Change goal opens onboarding's pace slider, a save keeps the pop-up open, and closing brings the bar up to date with focus on Change goal" do
    page.driver.browser.manage.window.resize_to(1440, 900)
    visit dashboard_path
    assert_selector "#dash-today-text", text: "of 120 min today"
    click_on "Change goal"
    assert_selector "dialog#pace-dialog[open] h2#pace-dialog-title", text: "How long can you code each day?"
    within("dialog#pace-dialog") do
      range = find("input[type=range]#user_pace_minutes")
      range.send_keys(:right) # 2 hours -> 3 hours (the slider moves by stop)
      assert_selector ".slider__pace", text: "3 hours a day"
      click_on "Save"
      assert_selector ".settings-saved", text: "Saved. Your daily goal is 3 hours a day."
      find("button[aria-label='Close your daily goal']").click
    end
    assert_no_selector "dialog#pace-dialog[open]"
    assert_selector "#dash-today-text", text: "of 180 min today"
    assert_equal 180, @user.reload.pace_minutes
    assert_focus(/\AA goal-card__change\b/, "after the page behind is refreshed, focus is on the new page's Change goal link")
  end

  SLIDER_GEOMETRY = <<~JS.freeze
    (() => {
      const mid = (e, axis) => { const r = e.getBoundingClientRect(); return axis === "x" ? (r.left + r.right) / 2 : (r.top + r.bottom) / 2 }
      const q = (s) => document.querySelector("dialog#pace-dialog " + s)
      const stops = [...document.querySelectorAll("dialog#pace-dialog .slider__stop")]
      const index = Number(q(".slider__input").value)
      return {
        thumbX: mid(q(".slider__thumb"), "x"), thumbY: mid(q(".slider__thumb"), "y"), trackY: mid(q(".slider__track"), "y"),
        fillRight: q(".slider__fill").getBoundingClientRect().right,
        markX: mid(stops[index].querySelector(".slider__mark"), "x"), labelX: mid(stops[index].querySelector(".slider__label"), "x"),
        labelLeft: stops[index].querySelector(".slider__label").getBoundingClientRect().left, labelRight: stops[index].querySelector(".slider__label").getBoundingClientRect().right,
        index: index, last: stops.length - 1,
        selection: String(getSelection())
      }
    })()
  JS

  test "the pace slider's thumb sits on the track under its fill and its stop's mark and label, drags and arrow keys move it, and a drag selects no text" do
    page.driver.browser.manage.window.resize_to(1440, 900)
    visit dashboard_path
    click_on "Change goal"
    within("dialog#pace-dialog") do
      range = find("input[type=range]#user_pace_minutes")
      stops = all(".slider__stop", visible: :all).size
      assert_operator stops, :>=, 2
      check_geometry = lambda do |where|
        g = page.evaluate_script(SLIDER_GEOMETRY)
        assert_in_delta g["trackY"], g["thumbY"], 1, "#{where}: the thumb is centered on the track"
        assert_in_delta g["thumbX"], g["fillRight"], 1, "#{where}: the fill reaches the thumb's center"
        assert_in_delta g["thumbX"], g["markX"], 1, "#{where}: the stop's mark is under the thumb"
        # The outer labels are inset so they stay on the slider: the first starts at its mark and the last ends at its mark. The others are centered on theirs.
        if g["index"] == 0
          assert_in_delta g["thumbX"], g["labelLeft"], 1, "#{where}: the first stop's label starts at the thumb"
        elsif g["index"] == g["last"]
          assert_in_delta g["thumbX"], g["labelRight"], 1, "#{where}: the last stop's label ends at the thumb"
        else
          assert_in_delta g["thumbX"], g["labelX"], 1, "#{where}: the stop's label is under the thumb"
        end
        assert_equal "", g["selection"], "#{where}: no page text is selected"
      end
      check_geometry.call("at the start")
      width = range.native.size.width
      builder = page.driver.browser.action
      builder.move_to(range.native, -(width / 2) + 22, 0).click_and_hold.move_to(range.native, 0, 60).move_by(width / 2 - 2, 0).release.perform # strays below the track
      assert_selector ".slider__pace", text: "5 hours a day"
      assert_equal stops - 1, range.value.to_i # the last stop: the slider now offers the whole pace grid, not six stops
      check_geometry.call("after a drag to the end")
      range.send_keys(:left)
      assert_selector ".slider__pace", text: "4 hours a day"
      check_geometry.call("after the left arrow")
      range.send_keys(:right, :right)
      assert_selector ".slider__pace", text: "5 hours a day"
    end
  end

  # The bar's labels never meet, at the widths where the long end label ("goal · ship") could reach the last commit label, met ("goal smashed", with its
  # check) or not. Today's time here is off the project, so the project stays short of a ship and the band shows the bar. With the goal met and nothing to ship the
  # band says "Done for the day." instead of the bar (Dashboard::Stage), so the bar is checked from just under the goal, where it still shows.
  test "the bar's labels never overlap between 481 and 540 wide, for 2, 3 and 4 hour goals, from a little coded to just short of the goal" do
    [ 481, 496, 515, 540 ].each do |width|
      viewport!(width, 900)
      [ 240, 180, 120 ].each do |pace|
        [ 7, pace - 5 ].each do |minutes|
          @user.update_columns(pace_minutes: pace)
          HourEntry.where(user_id: @user.id, local_date: @today).delete_all
          DailyResult.where(user_id: @user.id).delete_all
          code(@user, @today, minutes * 60, hackatime: nil)
          visit dashboard_path
          assert_selector "#dash-goal .goal-tick.is-marked", minimum: 1, visible: :all
          boxes = page.evaluate_script(<<~JS)
            [...document.querySelectorAll("#dash-goal .goal-tick__label, #dash-goal .goal-streak-mark__label")]
              .filter((el) => getComputedStyle(el).display !== "none" && el.getBoundingClientRect().width > 0)
              .map((el) => { const r = el.getBoundingClientRect(); return { text: el.textContent.trim(), left: r.left, right: r.right, top: r.top, bottom: r.bottom } })
          JS
          boxes.combination(2).each do |a, b|
            apart = a["right"] <= b["left"] || b["right"] <= a["left"] || a["bottom"] <= b["top"] || b["bottom"] <= a["top"]
            assert apart, "#{width}px, #{pace} min goal, #{minutes} min today: #{a["text"].inspect} meets #{b["text"].inspect}"
          end
        end
      end
    end
  end
end
