require "application_system_test_case"
require_relative "../support/unshipped_hours_helper"
require_relative "../support/fighters_helper"

# The fighters' arrows in a real browser: every arrow must end on the boss's painted body (not beside it), and the crowd must stay spread out after
# the tab was hidden and shown again, even when most of the crowd changed in between.
class BossArrowsSystemTest < ApplicationSystemTestCase
  include UnshippedHoursHelper
  include FightersHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    @boss = make_boss(name: "Gary", hp: 100_000, hp_per_hour_milli: 1_000)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def add_fighters(prefix, count)
    count.times.map do |i|
      user = fighter("#{prefix}#{i}", seconds: 4000, now: Time.current, ago: 1.hour)
      ship_damage(user, 3600, on: Time.current - 2.hours, boss: @boss) if i.even?
      user
    end
  end

  def sign_in
    visit root_path
    page.execute_script(<<~JS)
      const form = document.createElement("form"); form.method = "post"; form.action = "/auth/hack_club"
      const token = document.createElement("input"); token.type = "hidden"; token.name = "authenticity_token"
      token.value = document.querySelector("meta[name=csrf-token]")?.content || ""
      form.append(token); document.body.append(form); form.submit()
    JS
    assert_current_path dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((d) => d.close())")
  end

  def centers
    page.evaluate_script(<<~JS)
      [...document.querySelectorAll(".stage__fan:not(.stage__fan--leaving)")].map((f) => { const r = f.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2, radius: r.width / 2 } })
    JS
  end

  def assert_spread(label)
    circles = centers
    circles.combination(2).each do |a, b|
      assert_operator Math.hypot(a["x"] - b["x"], a["y"] - b["y"]), :>, [ a["radius"], b["radius"] ].max, "#{label}: two avatars sit on one place"
    end
  end

  # The page aims each arrow from the circle's box as it is at that moment, bob and all (an infinite animation of up to about 9px), and this test measures
  # with every bob at rest: an aim taken mid-bob put the tip that far off, which at 390px could be just past the edge of the body (`Expected 3 to be > 128`:
  # an edge pixel, on every failed CI run). So hold every bob and the boss's breathing at rest, let the circles finish gliding to their size, and have the
  # page aim again from there (it aims on a window resize) before measuring. The measurement below aims once more, but it reads the picture's box before it
  # pauses the breathing, and it would also catch a circle still gliding to its new size: both are at rest by then.
  def aim_at_rest
    wait_until("the boss's picture never loaded") { page.evaluate_script("(() => { const img = document.querySelector('.stage__art'); return img.complete && img.naturalWidth > 0 })()") }
    assert_no_selector ".stage__fan--entering, .stage__fan--leaving" # their pop and shrink are not at rest at a time of 0
    page.execute_script("document.getAnimations().forEach((a) => { if (a instanceof CSSAnimation && a.effect.getTiming().iterations === Infinity) { a.pause(); a.currentTime = 0 } })")
    wait_for_stable_layout(".stage__art, .stage__fan")
    page.execute_script("window.dispatchEvent(new Event('resize'))")
    wait_for_stable_layout(".stage__art, .stage__fan") # two frames: the aim runs in the first
  end

  [ [ 1440, 900 ], [ 390, 844 ] ].each do |width, height|
    test "at #{width}px wide every arrow ends inside the boss's painted body" do
      add_fighters("arrow", 7)
      sign_in
      resize_viewport_to(width, height) # the viewport, not the window: headless Chrome's viewport is not the window's size
      assert_selector ".stage__fan--hit-ship", minimum: 1
      aim_at_rest
      tips = page.evaluate_script(<<~JS)
        (async () => {
          const img = document.querySelector(".stage__art")
          await img.decode()
          const art = img.getBoundingClientRect()
          const canvas = document.createElement("canvas"); canvas.width = img.naturalWidth; canvas.height = img.naturalHeight
          const context = canvas.getContext("2d"); context.drawImage(img, 0, 0)
          const scale = Math.min(art.width / img.naturalWidth, art.height / img.naturalHeight)
          const ox = art.left + (art.width - img.naturalWidth * scale) / 2, oy = art.top + (art.height - img.naturalHeight * scale) / 2
          document.getAnimations().forEach((a) => { a.pause(); a.currentTime = 0 }) // every bob and the boss's breathing at rest
          // The script aimed while those were moving (the boss's picture breathes, the circles bob), so its last aim was made from a different frame than the
          // one measured below. Make it aim again from this resting frame and wait for it (it aims in the next animation frame).
          window.dispatchEvent(new Event("resize"))
          await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)))
          return [...document.querySelectorAll(".stage__fan--hit-ship, .stage__fan--hit-code")].map((fan) => {
            const r = fan.getBoundingClientRect(), s = getComputedStyle(fan)
            const tx = parseFloat(s.getPropertyValue("--tx")), ty = parseFloat(s.getPropertyValue("--ty"))
            const gap = parseFloat(s.getPropertyValue("--gap")), asize = parseFloat(s.getPropertyValue("--asize") || "0") || r.width * (fan.classList.contains("stage__fan--hit-ship") ? 1.1 : 0.8)
            const cx = r.left + r.width / 2, cy = r.top + r.height / 2
            const reach = r.width / 2 + gap + asize * 0.4 // the arrow's head: from the circle's middle to its tip
            const x = cx + tx * reach, y = cy + ty * reach
            const px = Math.floor((x - ox) / scale), py = Math.floor((y - oy) / scale)
            const alpha = px >= 0 && py >= 0 && px < img.naturalWidth && py < img.naturalHeight ? context.getImageData(px, py, 1, 1).data[3] : 0
            return { x, y, alpha, inside: x > art.left && x < art.right && y > art.top && y < art.bottom, tx, ty }
          })
        })()
      JS
      assert_operator tips.size, :>=, 3
      tips.each do |tip|
        assert tip["inside"], "an arrow's tip ends outside the boss's picture: #{tip}"
        assert_operator tip["alpha"], :>, 128, "an arrow's tip ends on empty space, not on the painted body: #{tip}"
      end
    end
  end

  test "the crowd stays spread out after the tab is hidden and shown, even when most of the crowd changed meanwhile" do
    old = add_fighters("old", 8)
    sign_in
    page.driver.browser.manage.window.resize_to(1440, 900)
    assert_selector ".stage__fan", minimum: 8
    assert_spread "before"
    old_keys = page.evaluate_script("[...document.querySelectorAll('.stage__fan')].map((f) => f.dataset.fighterKey)")
    HourEntry.where(user_id: old.map(&:id)).update_all(recorded_at: 30.hours.ago, local_date: 2.days.ago.to_date)
    add_fighters("new", 8)
    Bosses::Fighters.forget # the crowd is kept for 20 seconds, shared by everybody
    sleep 5.2 # the page asks for the crowd at most every 5 seconds
    page.execute_script("Object.defineProperty(document, 'hidden', { configurable: true, get: () => true }); document.dispatchEvent(new Event('visibilitychange'))")
    page.execute_script("window.dispatchEvent(new Event('resize'))")
    page.execute_script("Object.defineProperty(document, 'hidden', { configurable: true, get: () => false }); document.dispatchEvent(new Event('visibilitychange'))")
    swapped = false
    40.times do # until the poll has brought the new people in
      sleep 0.25
      now = page.evaluate_script("[...document.querySelectorAll('.stage__fan:not(.stage__fan--leaving)')].map((f) => f.dataset.fighterKey)")
      break if (swapped = (now - old_keys).size >= 8)
    end
    assert swapped, "the crowd was never redrawn"
    sleep 1.5 # the leaving circles are gone
    assert page.evaluate_script("document.querySelectorAll('.stage__fan--leaving').length").zero?
    assert_spread "after"
  end
end
