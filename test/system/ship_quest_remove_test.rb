require "application_system_test_case"
require_relative "../support/ships_test_support"
require_relative "../support/quests_helper"

# The quest write-up boxes of the ship form: each has a "Remove this quest" button wired to the same action as the chip's x, and the Add quest menu
# scrolls inside itself instead of being clipped by the sheet.
class ShipQuestRemoveSystemTest < ApplicationSystemTestCase
  include ShipsTestSupport
  include QuestsHelper

  setup do
    OmniAuth.config.test_mode = true
    Flipper.enable(:quests)
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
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

  test "Remove this quest unticks the quest and hides its box and chip" do
    quest = make_quest(starts_on: Date.current, title: "Duck quest")
    visit new_project_ship_path(@project)
    find("details.ship-addquest > summary").click
    find("[data-quest-option='#{quest.id}'] button").click
    assert_selector "[data-quest-id='#{quest.id}']", visible: :visible
    assert_selector "[data-quest-chip='#{quest.id}']", visible: :visible
    assert_selector "#quest-pick-#{quest.id}:checked", visible: :all

    within("[data-quest-id='#{quest.id}']") { click_button "Remove this quest" }

    assert_no_selector "[data-quest-id='#{quest.id}']", visible: :visible
    assert_no_selector "[data-quest-chip='#{quest.id}']", visible: :visible
    assert_no_selector "#quest-pick-#{quest.id}:checked", visible: :all
  end

  test "removing a finished quest by its chip hides its box too" do
    quest = make_quest(starts_on: Date.current, title: "Duck quest")
    visit new_project_ship_path(@project)
    find("details.ship-addquest > summary").click
    find("[data-quest-option='#{quest.id}'] button").click
    fill_in "quest-note-#{quest.id}", with: "Added a duck"
    find("#ship_description").click # leaving the box files it under Done
    assert_selector ".ship-sheet__done [data-quest-id='#{quest.id}']"

    find("[data-quest-chip='#{quest.id}'] button").click

    assert_no_selector "[data-quest-id='#{quest.id}']", visible: :visible
  end

  test "the Add quest menu is not clipped: it stays inside the sheet and scrolls inside itself" do
    Array.new(14) { |i| make_quest(starts_on: Date.current, title: "Quest number #{i}") }
    visit new_project_ship_path(@project)
    find("details.ship-addquest > summary").click
    menu = find(".ship-addquest__menu")
    assert_equal "auto", menu.evaluate_script("getComputedStyle(this).overflowY")
    assert menu.evaluate_script("this.scrollHeight > this.clientHeight"), "the menu should be taller than its box"
    inside = page.evaluate_script(<<~JS)
      (() => { const m = document.querySelector(".ship-addquest__menu").getBoundingClientRect(), s = document.querySelector(".ship-sheet").getBoundingClientRect(); return m.bottom <= s.bottom + 1 })()
    JS
    assert inside, "the menu should lie inside the sheet, not be cut off by it"
  end
end
