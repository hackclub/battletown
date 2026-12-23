require "application_system_test_case"
require_relative "../support/bosses_helper"

# The boss stage swaps to the next boss in a real browser, the way it does when a boss falls and the chain spawns its successor. A push (the
# public payload, nothing about the viewer) arrives first; the poll that follows is about the same boss and has to hand the page the viewer's
# own circle key, and the screen-reader parts follow the new boss. A payload that misses keys (a tab opened before a deploy) never breaks it.
class BossSwapSystemTest < ApplicationSystemTestCase
  include BossesHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    @first = make_boss(name: "Alpha Wyrm", hp: 100, hp_per_hour_milli: 1_000)
    BossName.create!(name: "Bravo Colossus")
    BossSetting.current.update!(next_hp: 100, next_hp_per_hour_milli: 1_000)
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

  # Alpha falls and Bravo takes over on the server, in one transaction, as a real defeat does.
  def defeat_alpha
    ship = ship_damage(users(:new_user), 100 * HOUR, on: Time.current, boss: @first)
    assert Bosses::Assign.settle(ship).defeated?
    Boss.live.first
  end

  def push(payload) = page.execute_script("document.querySelector('section.stage').dispatchEvent(new CustomEvent('boss-live:draw', { detail: #{payload.to_json} }))")

  test "after a push-started swap the poll stores the viewer's key, and the health bar's name and the live region follow the new boss" do
    assert_selector "label[for=stage-boss-health]", text: "Alpha Wyrm, boss, health", visible: :all

    second = defeat_alpha
    push(Bosses::Presenter.new(user: nil).public_payload.merge(at: (Time.current.to_f * 1000).to_i)) # public payload: no `you`, no key

    key = Bosses::Presenter.new(user: @user).own_key
    assert key.present?
    using_wait_time(10) do
      assert_selector "section.stage[data-boss-id='#{second.id}'][data-boss-live-own-key-value='#{key}']"
    end
    assert_selector "label[for=stage-boss-health]", text: "Bravo Colossus, boss, health", visible: :all
    assert_selector "section.stage [role=status][aria-live=polite]", text: /Alpha Wyrm was defeated\. Bravo Colossus has appeared at full health\./, visible: :all
    assert_selector "section.stage p.stage__announce", text: /Alpha Wyrm was defeated\./, visible: :visible # on the screen, not only for screen readers
    assert_selector "progress#stage-boss-health[value='100']"
    assert_selector "section.stage .stage__plate-text", text: "100/100", visible: :all
    assert_selector "#stage-boss-summary", text: "Boss at full health, no hits yet, 100 of 100 HP left.", visible: :all
  end

  test "the announcement tells the new boss's real health when hits have already landed on it" do
    second = defeat_alpha
    ship_damage(users(:new_user), 8 * HOUR, on: Time.current + 1.second, boss: second) # a ship after the spawn hits the new boss
    push(Bosses::Presenter.new(user: nil).public_payload.merge(at: (Time.current.to_f * 1000).to_i))

    assert_selector "section.stage p.stage__announce", text: /Bravo Colossus has appeared, 92 of 100 HP left\./
    assert_no_selector "section.stage p.stage__announce", text: /full health/
  end

  test "a payload from an old tab that misses keys, or has none of the new ones, does not throw and leaves the stage standing" do
    stale = { state: "in_progress", boss_id: @first.id, boss_name: "Alpha Wyrm", health_percent: 90, health_text: "90/100", fighters: [], next_boss_text: "The next boss is on its way.", ends_text: "Ends Thursday." }
    push(stale)
    assert_selector "progress#stage-boss-health[value='90']"
    assert_selector "section.stage .stage__plate-text", text: "90/100", visible: :all

    push({ fighters: [] }) # nothing but a list
    push({ state: "defeated", fighters: [] }) # a state this version does not have
    push({ boss_id: nil, health_percent: "lots", fighters: "none" })
    assert_selector "section.stage.stage--in-progress"
    assert_selector "progress#stage-boss-health[value='90']"
    assert_no_selector "section.stage p.stage__announce", text: /on its way/, visible: :all
    errors = page.driver.browser.logs.get(:browser).select { |entry| entry.level == "SEVERE" } if page.driver.browser.respond_to?(:logs)
    assert_empty Array(errors).reject { |entry| entry.message.include?("favicon") }
  end
end
