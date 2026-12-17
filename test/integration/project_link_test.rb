require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# The one "Link Hackatime projects" pop-up of the dashboard (the page's Turbo Frame): only the Hackatime projects, picked from a list,
# saved together or not at all. The project takes its name from the first one linked when it has none. A select chooses the project when there are
# two or more; /dashboard?hackatime=1 opens it. More in project_modal_test.rb.
class ProjectLinkTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include HackatimeHelper

  FRAME = { "Turbo-Frame" => "new_project" }.freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @project = make_project(@user, name: "Space Farm", hackatime: nil)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    stop_fake_hackatime
  end

  def serve_projects(names, status: 200)
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ status, { "projects" => names.map { |name| { "name" => name, "total_seconds" => 60 } } } ] }
    connect_hackatime(@user)
    fake
  end

  test "signed-out visitors are sent home" do
    delete logout_path
    get link_project_path(@project), headers: FRAME
    assert_redirected_to root_path
  end

  test "the page is the picker only: no name field, no typed field, no editor setup" do
    serve_projects([ "space-farm" ])
    get link_project_path(@project), headers: FRAME
    assert_select "h2.dialog__title", "Link Hackatime projects"
    assert_select "form[action=?]", link_project_path(@project)
    assert_select "input[name='project[name]']", 0
    assert_select "input#hackatime_project", 0
    assert_select "[data-controller=onboarding-editor]", 0
    assert_select "button", "Link it"
  end

  test "the dashboard lists the Hackatime projects to pick right there for a project with no link" do
    serve_projects([ "space-farm" ])
    get dashboard_path
    assert_select "form[action=?] input[type=checkbox][value='space-farm']", link_project_path(@project)
    assert_select "form[action=?] button", link_project_path(@project), text: "Link it"
  end

  test "with Hackatime connected the projects they have coded on are a searchable list of checkboxes, minus ones already linked" do
    make_project(@user, name: "Other", hackatime: "already-linked")
    fake = serve_projects([ "space-farm", "Zebra Game", "already-linked", "bad<name>", "alpha" ])
    get link_project_path(@project), headers: FRAME
    assert_response :success
    assert_select "[data-controller='multi-select']", 1
    assert_select "details.multi__box[open] summary.multi__summary[aria-labelledby='hackatime-projects-label']", "Choose projects"
    assert_select "input[type=search][aria-controls='hackatime-options'][hidden]", 1, "the search box shows once JavaScript runs"
    names = css_select("input[name='hackatime_link[hackatime_projects][]']").map { |box| box["value"] }
    assert_equal [ "alpha", "space-farm", "Zebra Game" ], names, "sorted, without the linked one and the unlinkable one"
    assert_select "label.multi__option[data-name='zebra game'] input"
    assert_select "input[name='hackatime_link[hackatime_project]']", 0, "no typed field, ever"
    request = fake.requests_for("GET", "/api/v1/authenticated/projects").sole
    assert_equal "true", request.query["include_archived"]
    assert request.query["start_date"].present? && request.query["end_date"].present?
  end

  test "choosing several projects links them all, in one save" do
    serve_projects([ "space-farm", "space-farm-api", "other" ])
    patch link_project_path(@project), params: { hackatime_link: { hackatime_projects: [ "space-farm", "space-farm-api" ] } }
    assert_redirected_to dashboard_path
    assert_equal [ "space-farm", "space-farm-api" ], @project.hackatime_links.order(:id).pluck(:hackatime_project)
    assert_equal "Space Farm", @project.reload.name, "a name the person gave stays"
    follow_redirect!
    assert_select ".toast", /Linked space-farm and space-farm-api/
  end

  test "changing the link opens the picker with the project's current Hackatime links ticked" do
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm", link_method: "manual")
    serve_projects([ "space-farm", "space-farm-api", "other" ])
    get link_project_path(@project), headers: FRAME
    assert_response :success
    assert_select "input[name='hackatime_link[hackatime_projects][]'][checked]", 1
    assert_select "input[name='hackatime_link[hackatime_projects][]'][value='space-farm'][checked]", 1
    assert_select "input[name='hackatime_link[hackatime_projects][]'][value='other'][checked]", 0
  end

  test "saving replaces the set: unticking unlinks, ticking links, and the toast says both" do
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm", link_method: "manual")
    code(@user, Date.current, 600)
    serve_projects([ "space-farm", "space-farm-api", "other" ])
    patch link_project_path(@project), params: { hackatime_link: { hackatime_projects: [ "space-farm-api" ] } }
    assert_redirected_to dashboard_path
    assert_equal [ "space-farm-api" ], @project.hackatime_links.pluck(:hackatime_project)
    assert_equal 1, HourEntry.where(user: @user).count, "time is never deleted"
    follow_redirect!
    assert_select ".toast", /Linked space-farm-api\. Unlinked space-farm\./
  end

  test "choosing none says so and links nothing" do
    serve_projects([ "space-farm" ])
    patch link_project_path(@project), params: { hackatime_link: { hackatime_projects: [] } }
    assert_response :unprocessable_content
    assert_select ".alert[data-variant=destructive]", /Add at least one Hackatime project/
    assert_select "input[name='hackatime_link[hackatime_projects][]']", 1
  end

  test "if one of the chosen is already linked elsewhere nothing is saved" do
    make_project(@user, name: "Other", hackatime: "taken")
    serve_projects([ "alpha", "taken" ])
    patch link_project_path(@project), params: { hackatime_link: { hackatime_projects: [ "alpha", "taken" ] } }
    assert_response :unprocessable_content
    assert_select ".alert[data-variant=destructive]", /taken is already linked to Other/
    assert_equal 0, @project.hackatime_links.count
    assert_select "input#hackatime-option-0[checked]"
  end

  test "when Hackatime cannot be asked the dropdown is switched off, says why and offers Try again; the button waits" do
    serve_projects([], status: 500)
    get link_project_path(@project), headers: FRAME
    assert_response :success
    assert_select "[data-controller='multi-select'][data-multi-select-disabled-value=true] summary[aria-disabled=true]", "Couldn't load your Hackatime projects"
    assert_select "#hackatime-projects-hint a[href=?]", link_project_path(@project, retried: 1), text: "Try again"
    assert_select ".projects-actions button[type=submit]", 0
    assert_select "a.btn[href=?]", dashboard_path, text: "Close"
    assert_select "input#hackatime_project, input[name='hackatime_link[hackatime_project]']", 0
  end

  test "with nothing coded yet the dropdown is switched off and says to start building first" do
    serve_projects([])
    get link_project_path(@project), headers: FRAME
    assert_select "summary[aria-disabled=true]", "Nothing to choose yet"
    assert_select "#hackatime-projects-hint", "No Hackatime projects to pick yet. Start building something with Hackatime running, then come back."
    assert_select ".projects-actions button[type=submit]", 0
  end

  test "not connected: the dropdown is switched off with a link to the dashboard" do
    get link_project_path(@project), headers: FRAME
    assert_select "summary[aria-disabled=true]", "Connect Hackatime to choose projects"
    assert_select "#hackatime-projects-hint a[href=?][data-turbo-frame=_top]", dashboard_path, text: "Connect Hackatime on your dashboard"
    assert_select ".projects-actions button[type=submit]", 0, "no faded Link it with no reason"
  end

  test "an old form that still posts the typed field still links" do
    patch link_project_path(@project), params: { hackatime_link: { hackatime_project: "typed-old" } }
    assert_redirected_to dashboard_path
    assert_equal [ "typed-old" ], @project.hackatime_links.pluck(:hackatime_project)
  end
end
