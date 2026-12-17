require "application_system_test_case"
require_relative "../support/bosses_helper"

# The boss history table on a phone (/admin/bosses): State and Damage are on the card of each boss, inside the screen, instead of off to the
# right of a table that scrolls sideways with no hint.
class AdminBossHistorySystemTest < ApplicationSystemTestCase
  include BossesHelper

  setup do
    OmniAuth.config.test_mode = true
    @admin = users(:onboarded)
    @original_admin_uids = ENV["ADMIN_HCA_UIDS"]
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @admin.hca_uid, extra: { raw_info: {} })
    make_boss(name: "Alpha Wyrm", defeated_at: Time.utc(2026, 11, 15))
    make_boss(name: "Bravo Colossus", spawned_at: Time.utc(2026, 11, 15))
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
    @original_admin_uids.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_admin_uids
  end

  # Whether the element sits inside the visible width of the screen.
  def on_screen?(element)
    page.evaluate_script("(() => { const r = arguments[0].getBoundingClientRect(); return r.left >= 0 && r.right <= window.innerWidth })()", element)
  end

  test "on a 375 pixel wide phone every boss card shows its State and Damage without a sideways scroll" do
    page.driver.browser.manage.window.resize_to(375, 900)
    visit "/admin/bosses"
    assert_selector "table.admin-table[data-variant~=cards] tbody tr", count: 2

    all("table.admin-table[data-variant~=cards] tbody tr").each do |row|
      within(row) do
        state = find("td[data-label='State']")
        damage = find("td[data-label='Damage (HP)']")
        assert on_screen?(state), "State is off screen"
        assert on_screen?(damage), "Damage is off screen"
        assert_equal "State", page.evaluate_script("getComputedStyle(arguments[0], '::before').content", state).delete('"')
      end
    end
    wrap = find(".table-container")
    assert_operator wrap.native.property("scrollWidth"), :<=, wrap.native.property("clientWidth"), "the table scrolls sideways"
  end

  test "on a wide screen it is still the one table with its column headings" do
    page.driver.browser.manage.window.resize_to(1400, 900)
    visit "/admin/bosses"
    assert_selector "thead th", text: "State"
    assert_selector "thead th", text: "Damage (HP)"
  end
end
