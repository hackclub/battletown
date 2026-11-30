require "application_system_test_case"
require_relative "../support/bosses_helper"

# The boss stage swaps to the next boss in a real browser. A push (the public payload, nothing about the viewer) arrives first; the poll that
# follows is about the same boss and has to hand the page the viewer's own circle key, and the screen-reader parts follow the new boss.
class BossSwapSystemTest < ApplicationSystemTestCase
  include BossesHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    friday = friday_on_or_before(Time.current.utc.to_date)
    @first = make_boss(starts_on: friday, name: "Alpha Wyrm", hp_seconds: 100 * HOUR)
    @second = make_boss(starts_on: friday + 7, name: "Bravo Colossus", hp_seconds: 100 * HOUR)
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

  test "after a push-started swap the poll stores the viewer's key, and the health bar's name and the live region follow the new boss" do
    assert_selector "label[for=stage-boss-health]", text: "Alpha Wyrm, weekly boss, health", visible: :all

    # Alpha falls and Bravo spawns on the server; the push reaches this page (public payload: no `you`, no key).
    @first.update_columns(defeated_at: 1.minute.ago)
    assert Bosses::Spawn.fill_vacancy
    push = Bosses::Presenter.new(user: nil).public_payload.merge(at: (Time.current.to_f * 1000).to_i)
    page.execute_script("document.querySelector('section.stage').dispatchEvent(new CustomEvent('boss-live:draw', { detail: #{push.to_json} }))")

    key = Bosses::Presenter.new(user: @user).own_key
    assert key.present?
    using_wait_time(10) do
      assert_selector "section.stage[data-boss-id='#{@second.id}'][data-boss-live-own-key-value='#{key}']"
    end
    assert_selector "label[for=stage-boss-health]", text: "Bravo Colossus, weekly boss, health", visible: :all
    assert_selector "section.stage [role=status][aria-live=polite]", text: /Alpha Wyrm was defeated\. Bravo Colossus has appeared at full health\./, visible: :all
    assert_selector "section.stage p.stage__announce", text: /Alpha Wyrm was defeated\./, visible: :visible # on the screen, not only for screen readers
  end

  test "the announcement tells the new boss's real health when hits have already landed on it" do
    @first.update_columns(defeated_at: 1.minute.ago)
    assert Bosses::Spawn.fill_vacancy
    ship_damage(users(:new_user), 8 * HOUR, on: Time.current + 1.second) # a ship after the spawn hits the new boss
    push = Bosses::Presenter.new(user: nil).public_payload.merge(at: (Time.current.to_f * 1000).to_i)
    page.execute_script("document.querySelector('section.stage').dispatchEvent(new CustomEvent('boss-live:draw', { detail: #{push.to_json} }))")

    assert_selector "section.stage p.stage__announce", text: /Bravo Colossus has appeared, 92% left\./
    assert_no_selector "section.stage p.stage__announce", text: /full health/
  end
end
