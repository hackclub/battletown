require "application_system_test_case"
require_relative "../support/unshipped_hours_helper"

# The lighter segment on the boss's health bar in a real browser: it lies over the right end of the health left, widens when more hours are
# coded and not shipped, shrinks when someone ships them, and goes away when the server has nothing to show.
class BossPreviewSystemTest < ApplicationSystemTestCase
  include UnshippedHoursHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    @boss = make_boss(name: "Alpha Wyrm", hp: 100, hp_per_hour_milli: 1_000) # a shipped hour is 1% of the bar
    @projects = unshipped_projects(3) # 6 hours: 6%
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

  def push(payload) = page.execute_script("document.querySelector('section.stage').dispatchEvent(new CustomEvent('boss-live:draw', { detail: #{payload.to_json} }))")

  def push_now = push(Bosses::Presenter.new(user: nil).public_payload.merge(at: (Time.current.to_f * 1000).to_i))

  # The segment's box and the bar's, in page pixels (string keys: they come out of the browser as JSON).
  def boxes
    page.evaluate_script(<<~JS)
      (() => {
        const box = (selector) => { const r = document.querySelector(selector).getBoundingClientRect(); return { left: r.left, right: r.right, width: r.width } }
        return { preview: box(".stage__preview"), bar: box("#stage-boss-health") }
      })()
    JS
  end

  # The width once the segment has stopped gliding (400 ms). The server writes data-percent into the page, but the segment sits still at the bar's left
  # end until boss_fighters_controller connects and sets its place (--left, --preview): a measurement taken before that saw no glide and read the
  # segment's left as the bar's (`Expected 364 to be > 364`), so wait for the controller's numbers, then for the boxes to hold still.
  def settle
    assert_selector ".stage__preview[style*='--preview']", visible: :all
    wait_for_stable_layout(".stage__preview, #stage-boss-health")
  end

  def preview_width
    settle
    boxes.dig("preview", "width")
  end

  test "it is visible after the real damage, inside the bar, and the page says it once in words" do
    assert_selector ".stage__preview[data-percent='6']:not([hidden])"
    settle # the segment glides from the bar's left end to its place for 400 ms after the page loads
    shown = boxes
    assert_operator shown.dig("preview", "width"), :>, 0
    assert_operator shown.dig("preview", "left"), :>, shown.dig("bar", "left")
    assert_operator shown.dig("preview", "right"), :<=, shown.dig("bar", "right")
    assert_operator shown.dig("preview", "width"), :<, shown.dig("bar", "width") * 0.1, "6% of the bar"
    assert_selector "#stage-boss-summary", text: /If everyone shipped the hours they have coded so far, the boss would lose about 6 more HP, 6% of its health\./, visible: :all
    # Decoration for the eyes only: the lane it sits in is aria-hidden (the sentence above is the one way assistive tech hears it).
    assert page.evaluate_script("document.querySelector('.stage__preview').closest('[aria-hidden=true]') !== null")
  end

  test "it widens when a player codes more, and the sentence follows" do
    before = preview_width
    unshipped_project("more", seconds: 9 * HOUR) # now 15 hours: 15%
    push_now

    assert_selector ".stage__preview[data-percent='15']"
    assert_operator preview_width, :>, before * 1.5
    assert_selector "#stage-boss-summary", text: /about 15 more HP, 15% of its health/, visible: :all
  end

  test "it shrinks when someone ships those hours, while the bar's damage grows" do
    unshipped_project("fourth") # four projects: 8 hours
    push_now
    assert_selector ".stage__preview[data-percent='8'][data-left='100']"
    wide = preview_width
    assert_operator wide, :>, 0

    Ships::Submit.call(project: @projects.first, attributes: ship_attrs, submit: true, now: Time.current) # two of the eight hours are damage now
    push_now

    assert_selector "progress#stage-boss-health[value='98']"
    assert_selector ".stage__preview[data-percent='6'][data-left='98']"
    assert_operator preview_width, :<, wide
  end

  test "it disappears when the server has nothing to show, and a payload without the key leaves it alone" do
    push({ state: "in_progress", boss_id: @boss.id, health_percent: 100, fighters: [] }) # an old tab's payload: no `preview`
    assert_selector ".stage__preview[data-percent='6']:not([hidden])"

    push(Bosses::Presenter.new(user: nil).public_payload.merge(preview: nil, preview_text: nil, preview_tip: nil))
    assert_selector ".stage__preview[hidden]", visible: :all
    assert_no_selector ".stage__preview", visible: :visible
    assert_selector "#stage-boss-summary", text: "Boss at full health, no hits yet, 100 of 100 HP left.", visible: :all
  end

  test "it follows the bar when the boss takes a hit, and never passes the bar's end" do
    push({ state: "in_progress", boss_id: @boss.id, health_percent: 4, health_text: "4/100", preview: { percent: 30, hp: 30, would_defeat: true } })
    assert_selector ".stage__preview[data-left='4'][data-percent='4']"
    settle
    shown = boxes
    assert_operator shown.dig("preview", "right"), :<=, shown.dig("bar", "right")
    assert_operator shown.dig("preview", "width"), :<=, shown.dig("bar", "width") * 0.08
  end

  test "the stripes stand still even when motion is allowed, and nonsense from the server throws no error" do
    assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('.stage__preview')).animationName")
    push({ preview: "lots", fighters: [] })
    push({ preview: { percent: "x" } })
    push({ health_percent: "x", preview: { percent: -3 } })
    assert_selector ".stage__preview[hidden]", visible: :all
    errors = page.driver.browser.logs.get(:browser).select { |entry| entry.level == "SEVERE" } if page.driver.browser.respond_to?(:logs)
    assert_empty Array(errors).reject { |entry| entry.message.include?("favicon") }
  end
end
