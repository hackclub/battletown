require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"

# The project edit page (app/views/projects/edit.html.erb, projects/edits): a read-first list of rows, each saved alone (test/integration/project_fields_test.rb),
# with Delete out of view in a closed fold.
class ProjectsEditPageTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    Project.create!(user: @user, name: "First one") # the first project is the active one
    @project = Project.create!(user: @user, name: "Space Farm", kind: "game", repo_url: "https://github.com/octo/space-farm", demo_url: "https://example.com/farm")
    @project.hackatime_links.create!(user: @user, hackatime_project: "space-farm", link_method: "manual")
    as_admin(@user)
  end

  def open_edit(**params)
    get edit_project_path(@project, params)
    assert_response :success
  end

  test "the name is the heading once, with its state beside it, and a way back" do
    open_edit
    assert_select "h1", 1
    assert_select "h1", "Space Farm"
    assert_select "a[href=?]", projects_path, "Back to your projects"
    assert_select ".badge[data-variant=primary]", 0
    assert_select "form.edit-head__activate button", "Make active"
    assert_select ".eyebrow", 0
    open_edit(from: "dashboard")
    assert_select "a[href=?]", dashboard_path, "Back to the dashboard"
  end

  test "the active project says Active" do
    @project.make_active!
    open_edit
    assert_select ".badge[data-variant=primary]", "Active"
    assert_select "form.edit-head__activate", 0
    assert_no_match(/archiv/i, response.body)
  end

  test "Delete sits in a closed fold, one line, and is confirmed with the name" do
    open_edit
    assert_select "details:not([open]) > summary", text: /Delete project/
    assert_select "details", text: /Removes Space Farm and its Hackatime links for good/
    assert_select "[data-turbo-confirm=?]", "Delete Space Farm? This can't be undone.", 1
    assert_no_match(/archiv/i, response.body)
  end

  test "a project with a ship waiting says why it can't be deleted instead of offering Delete" do
    insert_ship_sql!(raw_ship_values(@user, @project))
    open_edit
    assert_select "details", text: /Can't be deleted, because it has a ship waiting or approved\./
    assert_no_match(/Archive it instead/, response.body)
    assert_select "button", text: "Delete project", count: 0
    delete project_path(@project)
    assert_redirected_to projects_path
    assert_equal "Space Farm has a ship waiting or approved, so it can't be deleted.", flash[:alert]
    assert Project.exists?(@project.id)
  end

  test "ships are folded as Ships (n) only when there are some" do
    open_edit
    assert_select "summary", text: /Ships \(/, count: 0
    insert_ship_sql!(raw_ship_values(@user, @project, status: "approved", approved_seconds: 3600, reviewed_at: "2026-11-11 12:00:00"))
    open_edit
    assert_select "details:not([open]) > summary", /Ships \(1\)/
  end

  test "delete works" do
    delete project_path(@project)
    assert_not Project.exists?(@project.id)
  end

  test "someone else's project is a 404" do
    theirs = Project.create!(user: users(:new_user), name: "Secret")
    get edit_project_path(theirs)
    assert_response :not_found
  end

  test "a read-only list of rows with one button each, no page-level Save, and its next step as the one primary button" do
    open_edit
    assert_select ".edit-row", 5
    assert_select ".edit-row .edit-row__button", 5
    assert_select "button", text: /Save/, count: 0
    assert_select ".btn[data-variant=primary]", 0
    assert_select "#field_repo_url", text: /https:\/\/github.com\/octo\/space-farm/
    @project.update_columns(repo_url: nil)
    open_edit
    assert_select "#field_repo_url", text: /Not added yet. Needed to ship./
    assert_select "#field_repo_url a.edit-row__button", "Add"
    assert_select ".btn[data-variant=primary]", 1
    assert_select ".edit-head__step[data-turbo-frame=field_repo_url]", "Add a git link"
    @project.hackatime_links.destroy_all
    open_edit
    assert_select ".edit-head__step[data-turbo-frame=field_hackatime]", "Link a Hackatime project"
    assert_select "#field_hackatime", text: /None linked yet/
  end

  test "a missing playable link is the header's step, and the repeated 'Needed to ship.' stays on the row only" do
    @project.update_columns(demo_url: nil)
    open_edit
    assert_select ".edit-head__step[data-turbo-frame=field_demo_url]", "Add a playable link"
  end

  test "the shipping line is one sentence with one link" do
    open_edit
    assert_select ".edit-shipping", /No coded time to ship yet/
    assert_select ".edit-shipping a", 0
    @project.hackatime_links.destroy_all
    open_edit
    assert_select ".edit-head__step[data-turbo-frame=field_hackatime]", "Link a Hackatime project" # the header's button says it, so the sentence is left out
  end

  test "ship history in the edit page's fold is one fold, with the list open and the count said once" do
    insert_ship_sql!(raw_ship_values(@user, @project, status: "approved", approved_seconds: 3600, reviewed_at: "2026-11-11 12:00:00"))
    open_edit
    assert_select ".edit-fold .project__ships-history"
    assert_select ".edit-fold details", 0
    assert_select ".edit-fold .project__ships-list li", 1
    assert_select ".project__ships-latest a", /View/
  end

  test "the old version switch does nothing: no parameter, no picker, the same page" do
    open_edit
    plain = response.body
    get edit_project_path(@project, edit: "c")
    assert_select ".edit-row", 5
    assert_select ".edit-tabs__input", 0
    assert_no_match(/Versions/, response.body)
    assert_nil cookies[:project_variant_edit]
    assert_equal plain.scan(/class="edit-row/).size, response.body.scan(/class="edit-row/).size
  end
end
