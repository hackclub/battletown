require "test_helper"
require_relative "../support/ships_test_support"

# Structure checks for the restyled user pages: one h1, a label for every field, status as words, no inline style.
class RestyleStructureTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.utc(2026, 12, 1, 12) } # the pace grid shrinks as the event ends; the real clock would change the choices daily
  include ShipsTestSupport

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def assert_page_structure
    assert_response :success
    assert_select "h1", 1
    assert_select "[style]", 0
    assert_select "script:not([src]):not([nonce])", 0
    css_select("main input:not([type=hidden]):not([type=submit]):not([type=checkbox]), main select, main textarea").each do |field|
      assert css_select("label[for='#{field['id']}']").any? || field["aria-label"].present? || field.ancestors("label").any?, "no label for #{field['name']}"
    end
  end

  test "projects pages" do
    [ projects_path, link_projects_path, edit_project_path(@project) ].each do |path|
      get path
      assert_page_structure
    end
    get projects_path
    assert_select ".ov-row .badge[data-variant=primary]", text: "Active"
  end

  test "an empty projects list explains what a project is" do
    @project.destroy
    get projects_path
    assert_page_structure
    assert_select ".empty header p", /Add a project to get started/
  end

  test "ships pages show status in words and the requirements checklist" do
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), 3600) }
    get new_project_ship_path(@project)
    assert_select "progress", 0, "no progress bar on the ship form"
    assert_select "button[name=ship_action][value=submit]", /Submit 3 hours for review/
    ship = submit_ship(@project)
    get projects_path
    assert_page_structure
    assert_select ".ov-fact", text: "Waiting for review"
    get edit_project_path(@project)
    assert_page_structure
    assert_select ".project__ships .badge", text: "Waiting for review"
    get ship_path(ship)
    assert_page_structure
  end

  test "the settings page: notifications and profile" do
    get settings_path
    assert_page_structure
    assert_select "fieldset legend", 2, "the notifications group and the pace slider"
    assert_select ".option-setting label[for]", minimum: 1
  end
end
