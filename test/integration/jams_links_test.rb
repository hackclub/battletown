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

  test "the add-a-project page has the line under the name field" do
    sign_in_as @user
    get new_project_path
    assert_select "form .field p.field__hint", text: /Need an idea or a guide\? Browse Hack Club Jams/
    assert_jams_link "form"
    assert_select "input[name='project[based_on_tutorial]'], textarea", 0 # still only a name and the Hackatime picker: nothing else was added to the form
  end

  test "the line says a guide is fine but has to be made your own before shipping" do
    sign_in_as @user
    get new_project_path
    assert_select "form .field p.field__hint", text: /Starting from one is fine; you make it your own before you ship/
  end

  test "the add-a-project modal frame has it too" do
    sign_in_as @user
    get new_project_path, headers: { "Turbo-Frame" => "new_project" }
    assert_response :success
    assert_jams_link "turbo-frame#new_project"
  end

  test "the dashboard has it when the player has no project, and not when they do" do
    @user.projects.destroy_all
    sign_in_as @user
    get dashboard_path
    assert_jams_link ".stage__details"
    make_project(@user)
    get dashboard_path
    assert_select "a[href=?]", JAMS, 0
  end

  test "the projects page empty state has it, and a page with projects does not" do
    @user.projects.destroy_all
    sign_in_as @user
    get projects_path
    assert_jams_link ".projects-empty-card"
    make_project(@user)
    get projects_path
    assert_select "a[href=?]", JAMS, 0
  end

  test "the onboarding project step replaces the coming-soon placeholders with it" do
    patch onboarding_step_path("age"), params: { user: { age_group: "teen" } }
    patch onboarding_step_path("prize"), params: { user: { prize_key: "tshirt" } }
    get onboarding_step_path("project")
    assert_response :success
    assert_no_match(/coming soon/i, response.body)
    assert_jams_link ".onboarding__jams"
  end
end
