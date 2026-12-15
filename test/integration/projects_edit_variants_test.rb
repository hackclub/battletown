require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"

# The three versions of the project edit page (app/views/projects/edits): each renders, saves through Projects::SaveDetails, keeps what was typed on a failed
# save, and keeps Archive and Delete out of view. Players get version a; an admin picks with ?edit=.
class ProjectsEditVariantsTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    Project.create!(user: @user, name: "First one") # the first project is the active one
    @project = Project.create!(user: @user, name: "Space Farm", kind: "game", repo_url: "https://github.com/octo/space-farm", demo_url: "https://example.com/farm")
    @project.hackatime_links.create!(user: @user, hackatime_project: "space-farm", link_method: "manual")
    as_admin(@user)
  end

  def variant_of = response.body[/<!-- edit variant ([abc]) -->/, 1]

  def open_edit(variant, **params)
    get edit_project_path(@project, { edit: variant }.merge(params))
    assert_response :success
    assert_equal variant, variant_of
  end

  %w[a b c].each do |variant|
    test "version #{variant}: the name is the heading once, with its state beside it, and a way back" do
      open_edit(variant)
      assert_select "h1", 1
      assert_select "h1", "Space Farm"
      assert_select "a[href=?]", projects_path, "Back to your projects"
      assert_select ".badge--active", 0
      assert_select "form.edit-head__activate button", "Make active"
      assert_select ".eyebrow", 0
      open_edit(variant, from: "dashboard")
      assert_select "a[href=?]", dashboard_path, "Back to the dashboard"
    end

    test "version #{variant}: the active project says Active, an archived one says Archived" do
      @project.make_active!
      open_edit(variant)
      assert_select ".badge--active", "Active"
      assert_select "form.edit-head__activate", 0
      @project.archive!
      open_edit(variant)
      assert_select ".badge--muted", "Archived"
    end

    test "version #{variant}: Archive and Delete sit in a closed fold, one line each, and Delete is confirmed with the name" do
      open_edit(variant)
      assert_select "details:not([open]) > summary", /Archive or delete/
      assert_select "details", text: /Hides Space Farm and keeps everything/
      assert_select "details", text: /Removes Space Farm and its Hackatime links for good/
      assert_select "[data-turbo-confirm=?]", "Delete Space Farm? This can't be undone.", 1
    end

    test "version #{variant}: a project with a ship waiting says why it can't be deleted instead of offering Delete" do
      insert_ship_sql!(raw_ship_values(@user, @project))
      open_edit(variant)
      assert_select "details", text: /Can't be deleted, because it has a ship waiting or approved. Archive it instead./
      assert_select "button", text: "Delete project", count: 0
      delete project_path(@project)
      assert_redirected_to projects_path
      assert_match(/can't be deleted. Archive it instead/, flash[:alert])
      assert Project.exists?(@project.id)
    end

    test "version #{variant}: ships are folded as Ships (n) only when there are some" do
      open_edit(variant)
      assert_select "summary", text: /Ships \(/, count: 0
      insert_ship_sql!(raw_ship_values(@user, @project, status: "approved", approved_seconds: 3600, reviewed_at: "2026-11-11 12:00:00"))
      open_edit(variant)
      assert_select "details:not([open]) > summary", /Ships \(1\)/
    end

    test "version #{variant}: archive, unarchive and delete work" do
      patch archive_project_path(@project)
      assert @project.reload.status_archived?
      open_edit(variant)
      assert_select "details", text: /Puts Space Farm back among your projects/
      patch unarchive_project_path(@project)
      assert @project.reload.status_active?
      delete project_path(@project)
      assert_not Project.exists?(@project.id)
    end

    test "version #{variant}: someone else's project is a 404" do
      theirs = Project.create!(user: users(:new_user), name: "Secret")
      get edit_project_path(theirs, edit: variant)
      assert_response :not_found
    end
  end

  %w[a c].each do |variant| # b saves one row at a time (test/integration/project_fields_test.rb)
    test "version #{variant}: a failed save keeps what was typed and puts the error beside its field" do
      patch project_path(@project, edit: variant), params: { project: { name: "x" * 61, repo_url: "https://github.com/octo/other", demo_url: "example.org/play", kind: "tool", idea: "An idea" } }
      assert_response :unprocessable_content
      assert_equal variant, variant_of
      assert_select "input#project_name[value=?][aria-invalid=true]", "x" * 61
      assert_select "#project_name_error", /Name is too long/
      assert_select "input#project_repo_url[value=?]", "https://github.com/octo/other"
      assert_select "input#project_name[autofocus][aria-describedby~=project_name_error]", 1
      assert_equal "Space Farm", @project.reload.name
    end

    test "version #{variant}: a save tidies sloppy links, returns with the notice, and clearing a field clears it" do
      patch project_path(@project), params: { project: { name: "Space Farm 2", repo_url: "github.com/me/repo.git/", demo_url: "www.my-farm.com/play", kind: "game", idea: "" }, from: "dashboard" }
      assert_redirected_to dashboard_path
      assert_equal "Saved Space Farm 2.", flash[:notice]
      @project.reload
      assert_equal %w[https://github.com/me/repo https://www.my-farm.com/play], [ @project.repo_url, @project.demo_url ]
      patch project_path(@project), params: { project: { name: "Space Farm 2", repo_url: "", demo_url: "", kind: "game", idea: "" } }
      assert_redirected_to projects_path
      assert_nil @project.reload.repo_url
    end

    test "version #{variant}: ticking and unticking Hackatime projects links and unlinks" do
      patch project_path(@project), params: { project: { name: "Space Farm" }, hackatime_link: { managed: "1", shown: %w[space-farm], hackatime_projects: %w[space-farm rust-cli] } }
      assert_equal %w[space-farm rust-cli], @project.reload.hackatime_project_names
      patch project_path(@project), params: { project: { name: "Space Farm" }, hackatime_link: { managed: "1", shown: %w[space-farm rust-cli], hackatime_projects: %w[rust-cli] } }
      assert_equal %w[rust-cli], @project.reload.hackatime_project_names
    end
  end

  test "version a: four fields in view, the type and the idea folded, and the fold opens by itself on an error there" do
    open_edit("a")
    assert_select "form.projects-form input[type=text], form.projects-form input[type=hidden]", minimum: 3
    assert_select "details.edit-more:not([open]) summary", /More about the project \(optional\)/
    assert_select "details.edit-more select#project_kind", 1
    assert_select ".btn--primary", 1
    patch project_path(@project, edit: "a"), params: { project: { name: "Space Farm", idea: "x" * 501 } }
    assert_response :unprocessable_content
    assert_select "details.edit-more[open]", 1
    assert_select "#project_idea_error", /Idea is too long/
  end

  test "version a: the shipping line is one sentence with one link" do
    open_edit("a")
    assert_select ".edit-shipping", /No coded time to ship yet/
    @project.hackatime_links.destroy_all
    open_edit("a")
    assert_select ".edit-shipping", /can't be shipped until a Hackatime project is linked/
    assert_select ".edit-shipping a", 0
  end

  test "version b: a read-only list of rows with one button each, no page-level Save, and its next step as the one primary button" do
    open_edit("b")
    assert_select ".edit-row", 5
    assert_select ".edit-row .edit-row__button", 5
    assert_select "button", text: /Save/, count: 0
    assert_select ".btn--primary", 0
    assert_select "#field_repo_url", text: /https:\/\/github.com\/octo\/space-farm/
    @project.update_columns(repo_url: nil)
    open_edit("b")
    assert_select "#field_repo_url", text: /Not added yet. Needed to ship./
    assert_select "#field_repo_url a.edit-row__button", "Add"
    assert_select ".btn--primary", 1
    assert_select ".edit-head__step[data-turbo-frame=field_repo_url]", "Add a git link"
    @project.hackatime_links.destroy_all
    open_edit("b")
    assert_select ".edit-head__step[data-turbo-frame=field_hackatime]", "Link a Hackatime project"
    assert_select "#field_hackatime", text: /None linked yet/
  end

  test "version c: a normal page without the frame, a modal heading and a close button inside it, tabs that open on the one with the error" do
    open_edit("c")
    assert_select "input.edit-tabs__input[type=radio]", 3
    assert_select "input#edit-tab-details[checked]", 1
    assert_select "label[for=edit-tab-hackatime]", "Hackatime"
    assert_select "form#edit-form button.btn--primary", "Save changes"
    assert_select "button[form=edit-archive-form]", 1
    assert_select "form#edit-archive-form", 1
    assert_select "form#edit-form form", 0, "forms do not nest"
    assert_select ".edit-c__close", 0
    get edit_project_path(@project, edit: "c"), headers: { "Turbo-Frame" => "new_project" }
    assert_select "turbo-frame#new_project h2#modal-title", "Space Farm"
    assert_select ".edit-c__close[data-action='modal#close']", 1
    patch project_path(@project), params: { project: { name: "Space Farm", idea: "x" * 501 } }, headers: { "Turbo-Frame" => "new_project" }
    assert_response :unprocessable_content
    assert_select "input#edit-tab-more[checked]", 1
  end

  test "the edit link opens the pop-up only in version c" do
    get dashboard_path(edit: "c")
    assert_select "a[data-turbo-frame=new_project][href*='/edit']"
    get dashboard_path(edit: "a")
    assert_select "a[data-turbo-frame=new_project][href*='/edit']", 0
  end

  test "players always get version a" do
    sign_in_as users(:onboarded)
    ENV.delete("ADMIN_HCA_UIDS")
    get edit_project_path(@project, edit: "c")
    assert_equal "a", variant_of
  end

  test "version b: a missing playable link is the header's step, and the repeated 'Needed to ship.' stays on the row only" do
    @project.update_columns(demo_url: nil)
    open_edit("b")
    assert_select ".edit-head__step[data-turbo-frame=field_demo_url]", "Add a playable link"
  end

  test "ship history in the edit page's fold is one fold, with the list open and the count said once" do
    insert_ship_sql!(raw_ship_values(@user, @project, status: "approved", approved_seconds: 3600, reviewed_at: "2026-11-11 12:00:00"))
    open_edit("a")
    assert_select ".edit-fold .project__ships-history"
    assert_select ".edit-fold details", 0
    assert_select ".edit-fold .project__ships-list li", 1
    assert_select ".project__ships-latest a", /View/
  end

  test "version c: the shipping line is above the tabs once, the tab choice is not 'typed', and the Hackatime tab says when nothing is linked" do
    @project.hackatime_links.destroy_all
    open_edit("c")
    assert_select ".edit-c__ship .edit-shipping", 1
    assert_select ".edit-tabs__panel--more .edit-shipping", 0
    assert_select "input.edit-tabs__input[data-modal-ignore-dirty]", 3
    assert_select "label[for=edit-tab-hackatime] .edit-tabs__dot", 1
    assert_select "label[for=edit-tab-hackatime] .visually-hidden", /nothing linked yet/
    assert_select "form#edit-form button.btn--primary.btn--lg", "Save changes"
  end

  test "the time not yet shipped reads like the projects page, never in decimal hours" do
    open_edit("a")
    assert_no_match(/\d\.\d+ hours/, response.body[/class="edit-shipping".*?<\/p>/m].to_s)
  end

  test "the link labels say 'you need one to ship' only while that link is missing" do
    open_edit("a")
    assert_select "label[for=project_repo_url]", "Git link"
    @project.update_columns(repo_url: nil)
    open_edit("a")
    assert_select "label[for=project_repo_url]", "Git link (you need one to ship)"
  end
end
