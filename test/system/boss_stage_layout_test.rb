require "application_system_test_case"
require_relative "../support/unshipped_hours_helper"
require_relative "../support/fighters_helper"

# The boss's health bar in a real browser at the widths that broke it: the note that a boss fell never lands on the bar, a 60-letter name wraps
# above the bar on a phone instead of bursting out of it, and the lighter segment is lighter than the health it lies over.
class BossStageLayoutSystemTest < ApplicationSystemTestCase
  include UnshippedHoursHelper
  include FightersHelper

  LONG_NAME = "Supercalifragilisticexpialidocious the Garbage Collector".first(Boss::NAME_LENGTH.max)

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    first = make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000)
    ship = ship_damage(users(:new_user), 100 * HOUR, on: Time.current, boss: first)
    assert Bosses::Assign.settle(ship).defeated?
    Boss.live.first.update_columns(name: LONG_NAME) # a successor with the longest name staff may give it, and the "has appeared" note that comes with it
    unshipped_projects(3)
    visit root_path
    page.execute_script(<<~JS)
      const form = document.createElement("form")
      form.method = "post"
      form.action = "/auth/hack_club"
      const token = document.createElement("input")
      token.type = "hidden"
      token.name = "authenticity_token"
      token.value = document.querySelector("meta[name=csrf-token]")?.content || ""
      form.append(token)
      document.body.append(form)
      form.submit()
    JS
    assert_current_path dashboard_path
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def layout
    page.evaluate_script(<<~JS)
      (() => {
        const box = (selector) => { const r = document.querySelector(selector).getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom } }
        return {
          bar: box(".stage__bar"), name: box(".stage__plate--name"), plate: box(".stage__plate:not(.stage__plate--name)"), note: box(".stage__announce"),
          overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth
        }
      })()
    JS
  end

  [ 320, 390 ].each do |width|
    test "at #{width}px wide the note is under the bar, a 60-letter name is above it, and nothing is wider than the screen" do
      page.driver.browser.manage.window.resize_to(width, 900)
      assert_selector "p.stage__announce", text: /has appeared/
      box = layout

      assert_operator box["note"]["top"], :>=, box["bar"]["bottom"] - 1, "the note starts under the bar"
      assert_operator box["name"]["bottom"], :<=, box["bar"]["top"] + 1, "the whole name is above the bar"
      assert_operator box["plate"]["top"], :>=, box["bar"]["top"] - 1, "the HP text is on the bar"
      assert_operator box["plate"]["bottom"], :<=, box["bar"]["bottom"] + 1
      assert_operator box["name"]["left"], :>=, 0
      assert_operator box["name"]["right"], :<=, width
      assert_operator box["overflow"], :<=, 0, "no sideways scrolling"
      assert_equal LONG_NAME, page.evaluate_script("document.querySelector('.stage__plate--name .stage__plate-text').textContent")
    end
  end

  test "on a wide screen the name and the HP text sit on the bar and the note is under it" do
    page.driver.browser.manage.window.resize_to(1440, 900)
    assert_selector "p.stage__announce", text: /has appeared/
    box = layout

    [ "name", "plate" ].each do |key|
      assert_operator box[key]["top"], :>=, box["bar"]["top"] - 1, key
      assert_operator box[key]["bottom"], :<=, box["bar"]["bottom"] + 1, key
    end
    assert_operator box["name"]["right"], :<=, box["plate"]["left"], "the name gives way to the HP text"
    assert_operator box["note"]["top"], :>=, box["bar"]["bottom"] - 1
  end

  # The bar (clip-path) and the preview lane (positioned) paint over anything that is not positioned, which once left the banner an empty pink strip
  # with the text only in the page's source. The plates take no clicks (pointer-events: none), so the probe lets them take one, then asks which
  # element is on top at the middle of each plate: it must be the plate's own text, not the bar or the lane.
  [ [ 1440, 900 ], [ 1280, 720 ], [ 390, 844 ] ].each do |width, height|
    test "at #{width}px wide the boss's name and health are painted on top of the banner" do
      page.driver.browser.manage.window.resize_to(width, height)
      assert_selector "p.stage__announce", text: /has appeared/
      painted = page.evaluate_script(<<~JS)
        (() => {
          document.querySelectorAll("dialog[open]").forEach((dialog) => dialog.close()) // the free sticker's pop-up opens over the page by itself
          document.querySelectorAll(".stage__plates, .stage__plate").forEach((el) => { el.style.pointerEvents = "auto" })
          return [".stage__plate--name .stage__plate-text", ".stage__plate:not(.stage__plate--name) .stage__plate-text"].map((selector) => {
            const text = document.querySelector(selector)
            const r = text.getBoundingClientRect()
            const top = document.elementFromPoint(r.left + Math.min(r.width, 40) / 2, r.top + r.height / 2)
            return { selector, shown: r.width > 0 && r.height > 0, onTop: top === text || text.contains(top) }
          })
        })()
      JS
      painted.each do |item|
        assert item["shown"], "#{item["selector"]} has a size"
        assert item["onTop"], "#{item["selector"]} is painted over by something else"
      end
    end
  end

  # The lighter segment can lie under the whole banner (a lot of unshipped hours): the words are still the topmost thing at their spot.
  [ [ 1512, 900 ], [ 1280, 720 ], [ 390, 844 ] ].each do |width, height|
    test "at #{width}x#{height} the boss's name is the topmost element at its spot while the lighter segment lies under it" do
      unshipped_projects(80, seconds: 24 * HOUR, prefix: "big")
      page.driver.browser.manage.window.resize_to(width, height)
      visit dashboard_path
      assert_selector "p.stage__announce", text: /has appeared/
      page.execute_script('document.querySelectorAll("dialog[open]").forEach((dialog) => dialog.close())')
      page.execute_script('document.querySelectorAll(".stage__plates, .stage__plate").forEach((el) => { el.style.pointerEvents = "auto" })')
      # On a phone the name is a pill above the bar, so the words on the bar there are the health text; on a wide screen it is the name.
      selector = width >= 768 ? ".stage__plate--name .stage__plate-text" : ".stage__plate:not(.stage__plate--name) .stage__plate-text"
      probe = <<~JS
        (() => {
          const preview = document.querySelector(".stage__preview").getBoundingClientRect()
          const text = document.querySelector("#{selector}")
          const r = text.getBoundingClientRect()
          const x = r.left + Math.min(r.width, 40) / 2
          const y = r.top + r.height / 2
          const top = document.elementFromPoint(x, y)
          return { under: preview.width > 0 && preview.left <= x && preview.right >= x, onTop: top === text || text.contains(top), preview: [preview.left, preview.right], x: x }
        })()
      JS
      painted = page.evaluate_script(probe)
      50.times { break if painted["under"]; sleep 0.1; painted = page.evaluate_script(probe) } # the segment grows into place after the page loads
      assert painted["under"], "the lighter segment lies under the words #{painted.inspect}"
      assert painted["onTop"], "the words are painted over by something else"
    end
  end

  test "the lighter segment is lighter than the health fill under it" do
    page.driver.browser.manage.window.resize_to(1440, 900)
    assert_selector ".stage__preview:not([hidden])", visible: :all
    stripes = page.evaluate_script("getComputedStyle(document.querySelector('.stage__preview')).backgroundImage")
    assert_match(/linear-gradient/, stripes)
    assert_no_match(/rgb\(134, 13, 65\)/, stripes, "no dark deep pink in the stripes: they are cream washes over the pink")
    assert_match(/rgba\(255, 254, 245, 0\.\d+\)|color\(srgb 1 0\.996\d* 0\.96\d* \/ 0\.\d+\)/, stripes, "see-through cream")
  end

  # Twelve people (the most the stage draws) standing on the ground: no circle covers another's face, at the widths that broke it.
  [ [ 1280, 720 ], [ 1512, 900 ], [ 390, 844 ] ].each do |width, height|
    test "twelve fighters stand apart at #{width}x#{height}" do
      Rails.cache.clear
      12.times { |index| fighter("crowd#{index}", seconds: 900 + (index * 700), now: Time.current, ago: 30.minutes) }
      page.driver.browser.manage.window.resize_to(width, height)
      visit dashboard_path
      assert_selector ".stage__fan", minimum: 12
      boxes = page.evaluate_script(<<~JS)
        [...document.querySelectorAll(".stage__fan .stage__fighter")].map((el) => { const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom } })
      JS
      boxes.combination(2).each do |a, b|
        across = [ a["right"], b["right"] ].min - [ a["left"], b["left"] ].max
        down = [ a["bottom"], b["bottom"] ].min - [ a["top"], b["top"] ].max
        assert_not (across > 3 && down > 3), "two circles overlap by #{across.round}x#{down.round}px"
      end
      assert_operator boxes.map { |box| box["left"] }.min, :>=, 0, "nobody is cut off at the left edge"
      assert_operator boxes.map { |box| box["right"] }.max, :<=, page.evaluate_script("window.innerWidth"), "nobody is cut off at the right edge"
    end
  end

  # The streak corner (dashboard/_corner) once the free sticker is claimed: under the gear, clear of the coin tag and the banner, inside the screen.
  def streak_player!
    Order.create!(user: @user, prize_key: "signup_sticker", prize_name: "Free sticker", coins: 0, kind: "signup_sticker", idempotency_key: "sys-claim-#{@user.id}")
    today = Hours::Days.today(@user)
    DailyResult.where(user_id: @user.id).delete_all # signing in (setup) already settled yesterday with no time, and a settled day never changes
    [ today - 1, today ].each { |date| HourEntry.create!(user: @user, local_date: date, seconds: 1200, source: "manual", note: "streak", idempotency_key: "sys-streak-#{date}") }
  end

  [ [ 390, 844 ], [ 1440, 900 ] ].each do |width, height|
    test "at #{width}x#{height} the streak corner sits by the gear (beside it on a phone, under it on a wide screen), clear of the coin tag and the banner" do
      streak_player!
      page.driver.browser.manage.window.resize_to(width, height)
      visit dashboard_path
      assert_selector "[data-testid=streak-card] .streak-card__days", text: "2 days"
      boxes = page.evaluate_script(<<~JS)
        (() => {
          const box = (selector) => { const r = document.querySelector(selector).getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom } }
          return { corner: box(".stage__corner"), gear: box(".account-menu__button--gear"), coins: box(".stage__coins"), health: box(".stage__health"),
                   overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth }
        })()
      JS
      apart = ->(a, b) { a["right"] <= b["left"] + 1 || b["right"] <= a["left"] + 1 || a["bottom"] <= b["top"] + 1 || b["bottom"] <= a["top"] + 1 }
      assert apart.(boxes["corner"], boxes["coins"]), "the corner covers the coin tag: #{boxes.inspect}"
      assert apart.(boxes["corner"], boxes["health"]), "the corner covers the boss's health bar: #{boxes.inspect}"
      assert apart.(boxes["corner"], boxes["gear"]), "the corner covers the gear: #{boxes.inspect}"
      if width >= 1024
        assert_operator boxes["corner"]["top"], :>=, boxes["gear"]["bottom"] - 1, "on a wide screen it hangs under the gear"
      else
        assert_operator boxes["corner"]["right"], :<=, boxes["gear"]["left"] + 1, "on a phone it stands beside the gear, so the top row stays short"
      end
      assert_operator boxes["corner"]["left"], :>=, 0
      assert_operator boxes["corner"]["right"], :<=, width
      assert_operator boxes["overflow"], :<=, 0, "no sideways scrolling"
    end
  end

  test "Change goal opens the pop-up, a quick choice saves it for tomorrow, and closing it brings the corner up to date" do
    streak_player!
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
  end
end
