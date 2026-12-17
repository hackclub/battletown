require "application_system_test_case"
require_relative "../support/fighters_helper"
require_relative "../support/quests_helper"
require_relative "../support/ship_events_helper"

# Where the fighters stand on the v2 dashboard at laptop sizes (Armand, 2026-12-17: "things overlapping and the people not being positioned correctly",
# "positioned in a similar way on the left as to the right").
# The rule: you stand in front of the boss's feet, on the middle line. Your team stands beside you, alternately left and right (places p1/p2, p3/p4 ...,
# c1/c2, c3/c4: odd left, even right), and the one "+" circle takes the next team place, so it sits on one side by design. Everybody stands on the ground,
# clear of every other part (the Quests card, the boss's bar, the band under the arena), and each pair has the same distance from the boss's middle and the
# same height, whatever pushes them (boss_fighters_controller.js, keepInView).
class BossFightersPlacementSystemTest < ApplicationSystemTestCase
  include FightersHelper
  include QuestsHelper
  include ShipEventsHelper

  setup do
    OmniAuth.config.test_mode = true
    %i[dashboard_v2 quests team].each { |flag| Flipper.enable(flag) }
    @user = users(:onboarded)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000)
    3.times { |index| make_quest(starts_on: Time.zone.today, title: "Quest #{index}", difficulty: %w[easy medium hard][index]) }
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

  # Every circle's box (the walking picture inside the idle bob is ignored: the animation is switched off so the boxes are the places themselves).
  def stage_boxes
    # The animation is switched off with a constructed style sheet (the page's CSP blocks an inline <style>), and a circle then glides from where the bob had lifted it to
    # its place, so wait until every box holds still before measuring.
    page.execute_script(<<~JS)
      document.querySelectorAll("dialog[open]").forEach((dialog) => dialog.close())
      if (!window.freezeFans) {
        window.freezeFans = new CSSStyleSheet()
        window.freezeFans.replaceSync(".stage__fan, .stage__fan * { animation: none !important }")
        document.adoptedStyleSheets = [...document.adoptedStyleSheets, window.freezeFans]
      }
    JS
    wait_for_stable_layout(".stage__fan .stage__fighter")
    page.evaluate_script(<<~JS)
      (() => {
        const box = (el) => { const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom } }
        const part = (selector) => { const el = document.querySelector(selector); return el && el.offsetParent ? box(el) : null }
        const arena = document.querySelector(".stage__arena")
        const ground = getComputedStyle(arena, "::before")
        return {
          fans: [...document.querySelectorAll(".stage__fan")].map((fan) => ({ place: (/stage__fan--((?:p|c)\\d+)/.exec(fan.className) || [])[1], box: box(fan.querySelector(".stage__fighter")) })),
          ring: box(document.querySelector(".stage__ring")),
          arena: box(arena),
          groundTop: arena.getBoundingClientRect().top + parseFloat(ground.top) || arena.getBoundingClientRect().top,
          card: part(".stage__quest-rows"),
          band: part(".stage--v2 .stage__next")
        }
      })()
    JS
  end

  def overlap(a, b) = [ [ a["right"], b["right"] ].min - [ a["left"], b["left"] ].max, [ a["bottom"], b["bottom"] ].min - [ a["top"], b["top"] ].max ]

  [ [ 1100, 790 ], [ 1250, 800 ], [ 1390, 800 ] ].each do |width, height|
    [ 3, 11 ].each do |crowd|
      test "at #{width}x#{height} with #{crowd} fighters they stand on the ground, clear of the Quests card and the band, and the two sides mirror" do
        Rails.cache.clear
        crowd.times { |index| fighter("place#{index}", seconds: 900 + (index * 700), now: Time.current, ago: 30.minutes) }
        resize_viewport_to(width, height)
        visit dashboard_path
        assert_selector ".stage__fan", minimum: [ crowd, 2 ].min
        assert_selector ".stage__quest-rows", visible: :visible if width >= 1440 && height >= 740 # under 90rem wide or 740px tall the card is the Quests marker and its sheet
        sleep 0.6 # the first placement glides in
        found = stage_boxes
        fans = found["fans"]
        assert_operator fans.size, :>=, 2

        fans.each do |fan|
          box = fan["box"]
          assert_operator box["left"], :>=, 0, "#{fan["place"]} is inside the window at the left"
          assert_operator box["right"], :<=, width, "#{fan["place"]} is inside the window at the right"
          assert_operator box["bottom"], :<=, found["band"]["top"] + 1, "#{fan["place"]} stands on the ground, not on the band" if found["band"]
          assert_operator (box["top"] + box["bottom"]) / 2, :>=, found["groundTop"] - 1, "#{fan["place"]} stands on the hill, not in the sky"
          if found["card"]
            across, down = overlap(box, found["card"])
            assert_not (across > 0 && down > 0), "#{fan["place"]} is under the Quests card"
          end
        end

        fans.combination(2).each do |a, b|
          across, down = overlap(a["box"], b["box"])
          assert_not (across > 3 && down > 3), "#{a["place"]} and #{b["place"]} overlap by #{across.round}x#{down.round}px"
        end

        # Mirror: each odd place (left) against the next even one (right) is the same distance from the boss's middle, at the same height.
        middle = (found["ring"]["left"] + found["ring"]["right"]) / 2
        by_place = fans.to_h { |fan| [ fan["place"], fan["box"] ] }
        pairs = 0
        by_place.each do |place, box|
          kind, number = place[0], place[1..].to_i
          next if number.zero? || number.even?

          other = by_place["#{kind}#{number + 1}"] or next
          pairs += 1
          left_distance = middle - (box["left"] + box["right"]) / 2
          right_distance = (other["left"] + other["right"]) / 2 - middle
          assert_in_delta left_distance, right_distance, 3, "#{place} and #{kind}#{number + 1} are the same distance from the boss"
          # The middle of each circle, not its top: the two of a pair can be of different sizes (their damage tiers), and the place is the circle's middle.
          assert_in_delta (box["top"] + box["bottom"]) / 2, (other["top"] + other["bottom"]) / 2, 3, "#{place} and #{kind}#{number + 1} stand at the same height"
        end
        assert_operator pairs, :>=, 1 if crowd > 3
        you = by_place["p0"]
        assert_in_delta middle, (you["left"] + you["right"]) / 2, 3, "you stand on the boss's middle line" if you
      end
    end
  end

  # The dashboard is one screen: at laptop sizes it never scrolls, whatever is in it (a three-line boss announcement, the running ship event's "Limited sticker" line on top of the Quests card, the Ship button).
  [ [ 1100, 790 ], [ 1024, 720 ], [ 1250, 800 ], [ 1390, 800 ], [ 1440, 900 ] ].each do |width, height|
    test "at #{width}x#{height} the dashboard does not scroll, even with a long announcement and the ship event's line on the Quests card" do
      Rails.cache.clear
      Flipper.enable(:ship_event)
      make_event(starts_at: 1.day.ago, ends_at: 6.days.from_now)
      6.times { |index| fighter("place#{index}", seconds: 900 + (index * 700), now: Time.current, ago: 30.minutes) }
      Boss.live.first.update_columns(name: "Supercalifragilisticexpialidocious the Garbage Collector".first(Boss::NAME_LENGTH.max))
      resize_viewport_to(width, height)
      visit dashboard_path
      assert_selector ".stage__fan", minimum: 2
      page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
      assert_selector ".stage__quest-rows .ship-event-line", visible: :visible if width >= 1440 && height >= 740 # the real line stands on the card (the marker's sheet holds it when the card is away)
      page.execute_script("window.dispatchEvent(new Event('resize'))")
      sleep 0.8
      sizes = page.evaluate_script("({ tall: document.documentElement.scrollHeight, high: window.innerHeight, wide: document.documentElement.scrollWidth, across: window.innerWidth })")
      assert_equal sizes["high"], sizes["tall"], "the page is as tall as the window: it does not scroll"
      assert_operator sizes["wide"], :<=, sizes["across"], "no sideways scrolling"
    end
  end

  test "a poll that redraws the crowd leaves every fighter where it stood" do
    Rails.cache.clear
    8.times { |index| fighter("place#{index}", seconds: 900 + (index * 700), now: Time.current, ago: 30.minutes) }
    resize_viewport_to(1250, 800)
    visit dashboard_path
    assert_selector ".stage__fan", minimum: 8
    sleep 0.6
    before = stage_boxes["fans"].to_h { |fan| [ fan["place"], fan["box"] ] }
    # The poll's own call, three times, with the window's resize in between: the same circles must come back to the same places.
    3.times do
      page.execute_script("const el = document.querySelector('[data-controller~=boss-fighters]'); window.Stimulus.getControllerForElementAndIdentifier(el, 'boss-fighters').refresh()")
      page.execute_script("window.dispatchEvent(new Event('resize'))")
      sleep 0.7
    end
    after = stage_boxes["fans"].to_h { |fan| [ fan["place"], fan["box"] ] }
    before.each do |place, box|
      assert_in_delta box["left"], after[place]["left"], 2, "#{place} moved sideways"
      assert_in_delta (box["top"] + box["bottom"]) / 2, (after[place]["top"] + after[place]["bottom"]) / 2, 2, "#{place} moved up or down"
    end
  end
end
