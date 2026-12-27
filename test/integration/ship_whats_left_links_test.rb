require "test_helper"
require_relative "../support/ships_test_support"

# "What's left" on the ship form: each line is a link to the section it is about (the section's own id), and the phone bar's count is a button that
# goes to the first open one (ship_form_controller.js scrolls there and focuses the first thing to do).
class ShipWhatsLeftLinksTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), 3600) }
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "every line in What's left links to the id of its own section, and that section is on the page" do
    get new_project_ship_path(@project)
    assert_response :success
    keys = css_select(".ship-left > li[data-todo]").map { |li| li["data-todo"] }
    assert_includes keys, "built"
    assert_includes keys, "code"
    assert_includes keys, "play"
    assert_includes keys, "tutorial"
    keys.each do |key|
      assert_select ".ship-left > li[data-todo='#{key}'] a.ship-left__link[href='#ship-item-#{key}'][data-action='ship-form#goto']", 1
      assert_select "section#ship-item-#{key}[data-key='#{key}']", 1
    end
  end

  test "the phone bar's count is a button that goes to the first open section" do
    get new_project_ship_path(@project)
    assert_select ".ship-phone-bar button.ship-pill[data-ship-form-target='barCount'][data-action='ship-form#goFirst']", 1
  end
end
