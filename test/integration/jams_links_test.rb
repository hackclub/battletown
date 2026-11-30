require "test_helper"
require_relative "../support/ships_test_support"

# Hack Club Jams: wherever a player decides what to build there is one plain external link (Jams::URL), in a new tab, and no guide pages of our own.
class JamsLinksTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  JAMS = "https://jams.hackclub.com".freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def assert_jams_link(scope = "body")
    assert_select "#{scope} a[href=?][target=_blank][rel='noopener noreferrer']", JAMS, text: "Browse Hack Club Jams"
  end

  test "the address is one constant" do
    assert_equal JAMS, Jams::URL
    sources = Dir[Rails.root.join("{app,config,lib}/**/*.{rb,erb,yml,js}")].reject { |path| path.end_with?("app/services/jams.rb") }
    scattered = sources.select { |path| File.read(path).include?("jams.hackclub.com") }
    assert_equal [], scattered.map { |path| path.delete_prefix("#{Rails.root}/") }, "write the Jams address only in Jams::URL"
  end

  test "Follow a guide on the dashboard goes to Jams, the one guide address" do
    @user.update_columns(guide_choice: nil)
    sign_in_as @user
    post dashboard_guide_path, params: { choice: "guide" }
    assert_redirected_to JAMS
    assert_equal "guide", @user.reload.guide_choice
    assert_equal JAMS, DashboardHelper::GUIDES_URL
  end

  test "the dashboard and the projects page have no second guide link" do
    @user.projects.destroy_all
    sign_in_as @user
    get dashboard_path
    assert_select ".stage__details a[href=?]", JAMS, 0
    get projects_path
    assert_select "a[href=?]", JAMS, 0
  end
end
