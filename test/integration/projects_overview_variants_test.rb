require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"

# The three versions of the projects overview (app/views/projects/overviews/_a|_b|_c): what each shows for the same set of projects, and what all share.
class ProjectsOverviewVariantsTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @user.projects.destroy_all
    @today = Hours::Days.today(@user.time_zone)
    @active = make_project(@user, name: "Space Farm", hackatime: "space-farm") # the first one is the active project
    @active.update!(repo_url: REPO)
    code(@user, @today, 3 * 3600 + 300)
    @sent_back = make_project(@user, name: "Pixel Dungeon", hackatime: "pixel-dungeon")
    @sent_back.update!(repo_url: REPO)
    code(@user, @today - 4, 1800, hackatime: "pixel-dungeon")
    submit_ship(@sent_back).update_columns(status: "changes_needed", reviewed_at: Time.current, rejection_reason: "Fix the link", review_todos: [ "Fix the link" ])
    @bare = make_project(@user, name: "Weather Bot", hackatime: nil)
    @closed = make_project(@user, name: "Closed Case", hackatime: "closed-case")
    code(@user, @today - 6, 600, hackatime: "closed-case")
    submit_ship(@closed).update_columns(status: "rejected", reviewed_at: Time.current, rejection_reason: "Not original")
    @archived = make_project(@user, name: "Old Tetris Clone", hackatime: "tetris")
    @archived.archive!
    as_admin(@user)
  end

  def overview(variant) = get(projects_path(overview: variant)) && response.body
  def primaries = css_select(".btn--primary")
  def names = css_select(".ov-name").map { |node| node.text.squish }

  # --- shared by all three ---

  test "every version has the heading, the one lead line, a New project pop-up link and the modal once" do
    %w[a b c].each do |variant|
      overview(variant)
      assert_match "<!-- overview variant #{variant} -->", response.body
      assert_select "h1", "Your projects"
      assert_select "p.lead", "Your active project is the one your dashboard follows."
      assert_select "a.btn[href=?][data-turbo-frame=new_project]", new_project_path, text: /New project/
      assert_select "dialog.modal", 1
    end
  end

  test "the page behind a pop-up has no modal of its own, so a saved project becomes a normal visit" do
    %w[a b c].each do |variant|
      get projects_path(overview: variant), headers: { "Turbo-Frame" => "new_project" }
      assert_select "dialog.modal", 0, "version #{variant}: a frame response must not hold the frame the pop-up loads into"
    end
  end

  test "every version shows only one primary button, the active project's next step" do
    %w[a b c].each do |variant|
      overview(variant)
      assert_equal 1, primaries.size, "version #{variant}"
      assert_equal "Ship", primaries.first.text.squish
    end
  end

  test "every version lists archived projects in a closed disclosure, with Unarchive and a link to the project" do
    %w[a b c].each do |variant|
      overview(variant)
      assert_select "details.ov-archived:not([open]) > summary", text: /Archived \(1\)/
      assert_select "details.ov-archived form[action=?] button", unarchive_project_path(@archived), text: /Unarchive/
      assert_select "details.ov-archived a[href=?]", edit_project_path(@archived), text: "Old Tetris Clone"
    end
  end

  test "every version links a project's name to its page and shows the one fact" do
    %w[a b c].each do |variant|
      overview(variant)
      assert_includes response.body, "3h 05m not shipped yet"
      assert_includes response.body, "Changes needed"
      assert_includes response.body, "No Hackatime project yet"
      assert_select "a[href=?]", edit_project_path(@bare) unless variant == "c" # version c opens the project's panel first, and links Edit inside it
    end
  end

  test "a rejected project is shown as Rejected with no way to make it active" do
    %w[a b c].each do |variant|
      overview(variant)
      assert_select ".badge", text: "Rejected", minimum: 1
      assert_select "form[action=?]", activate_project_path(@closed), 0
      assert_select "input[type=radio][value=?]", @closed.id.to_s, 0
    end
  end

  test "no project facts that belong on the project's page appear on the overview, except version c's panel" do
    %w[a b].each do |variant|
      overview(variant)
      assert_select ".chip-name", 0
      assert_select ".project__ships", 0
      assert_select "form[action=?]", archive_project_path(@active), 0
      assert_not_includes response.body, "Type:"
    end
  end

  test "the empty user sees one card and New project as the one primary button" do
    @user.projects.destroy_all
    %w[a b c].each do |variant|
      overview(variant)
      assert_select ".empty .empty__title", "No projects yet"
      assert_equal 1, primaries.size
      assert_select ".btn--primary[data-turbo-frame=new_project]", text: /New project/
      assert_select "details.ov-archived", 0
    end
  end

  test "at the project limit the button is one plain line" do
    (Project::MAX_PER_USER - @user.projects.count).times { |i| Project.create!(user: @user, name: "Extra #{i}", kind: "game") }
    %w[a b c].each do |variant|
      overview(variant)
      assert_select "a[href=?]", new_project_path, 0
      assert_select "p.projects-limit", "You have #{Project::MAX_PER_USER} projects, the most you can have."
    end
  end

  test "the Hackatime suggestions note and the approved-coins note still show above the list" do
    @active.link_suggestions.create!(hackatime_project: "other-thing")
    @bare.hackatime_links.create!(user_id: @user.id, hackatime_project: "wb", link_method: "manual")
    code(@user, @today - 8, 600, hackatime: "wb")
    approved = submit_ship(@bare)
    approved.update_columns(status: "approved", approved_seconds: approved.coded_seconds, reviewed_at: Time.current)
    %w[a b c].each do |variant|
      overview(variant)
      assert_select ".projects-suggest"
    end
  end

  test "players without the override always get the default version" do
    delete "/sign_out" rescue nil
    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    sign_in_as @user
    get projects_path(overview: "c")
    assert_match "<!-- overview variant #{ProjectVariants::DEFAULTS[:overview]} -->", response.body
  end

  # --- version a ---

  test "version a: the active project on top with its next step, the others as rows with Make active" do
    overview("a")
    assert_select "section.ov-active", 1
    assert_select "section.ov-active .badge--active", "Active"
    assert_select "section.ov-active a.btn--primary", "Ship"
    assert_select "#ov-others-heading", "Other projects"
    assert_select "section[aria-labelledby=ov-others-heading] li.ov-row", 3 # Pixel Dungeon, Weather Bot, Closed Case
    assert_select "form[action=?][method=post]", activate_project_path(@sent_back, return_to: "projects")
    assert_select "li.ov-row a.ov-step", text: "Fix and ship again" # urgent steps show on a row; others do not
    assert_select "li.ov-row a.ov-step", 1
  end

  test "version a: with one project there is no Other projects section" do
    @user.projects.where.not(id: @active.id).destroy_all
    overview("a")
    assert_select "section.ov-active", 1
    assert_select "#ov-others-heading", 0
  end

  test "version a: making a project active from the row lands back on the page with the notice" do
    patch activate_project_path(@sent_back, return_to: "projects")
    assert_redirected_to projects_path
    follow_redirect!
    assert_select ".flash", text: /Pixel Dungeon is now your active project\./
    assert_select "section.ov-active", text: /Pixel Dungeon/
  end

  # --- version b ---

  test "version b: a radio group with a legend, the active project checked, saving at once" do
    overview("b")
    assert_select "form.ov-choose[action=?][method=post][data-controller=change-submit]", active_projects_path do
      assert_select "input[name=_method][value=patch]"
      assert_select "fieldset legend", "Active project"
      assert_select "input[type=radio][name=project_id]", 3 # no radio for the rejected one
      assert_select "input[type=radio][checked][value=?]", @active.id.to_s
      assert_select "input[type=radio][checked]", 1
      assert_select "noscript", /Save/
    end
  end

  test "version b: the name is a link outside the radio's label" do
    overview("b")
    assert_select "label.ov-pick a", 0
    assert_select "li.ov-row--b a.ov-name[href=?]", edit_project_path(@sent_back)
    assert_select "label[for=ov-pick-#{@sent_back.id}]"
  end

  test "version b: only the active row's step is primary; the others' steps are plain buttons" do
    overview("b")
    assert_select "li.ov-row--b a.btn", 3 # no step for the rejected one
    assert_select "li.ov-row--b a.btn--primary", 1
  end

  test "version b: with one live project there is no radio" do
    @user.projects.where.not(id: @active.id).destroy_all
    overview("b")
    assert_select "input[type=radio]", 0
    assert_select "form.ov-choose", 0
    assert_select "li.ov-row--b", 1
  end

  # --- version c ---

  test "version c: an accordion that shares one name, with the active project open" do
    overview("c")
    assert_select "details.ov-acc[name=ov-projects]", 4
    assert_select "details.ov-acc[open]", 1
    assert_select "details.ov-acc[open] .badge--active", "Active"
    assert_select "details.ov-acc summary .icon--chevron-down", 4
  end

  test "version c: the panel has the next step, Make active, the facts, the ship history, Edit and Archive" do
    overview("c")
    assert_select "details.ov-acc[open] a.btn--primary", "Ship"
    assert_select "details.ov-acc[open] .chip-name", "space-farm"
    assert_select "details.ov-acc[open] a[rel~=noopener]", minimum: 1 # the git link
    assert_select "details.ov-acc[open] .project__ships"
    assert_select "details.ov-acc[open] a[href=?]", edit_project_path(@active), text: "Edit"
    assert_select "details.ov-acc form[action=?] button", archive_project_path(@active), text: /Archive/
    assert_select "details.ov-acc:not([open]) form[action=?] button", activate_project_path(@sent_back, return_to: "projects"), text: /Make active/
    assert_select "details.ov-acc[open] form[action*=activate]", 0 # the active one has nothing to switch to
  end

  test "version c: the panel's action row has at most three buttons and one primary" do
    overview("c")
    css_select(".ov-panel__actions").each do |row|
      assert_operator css_select(row, ".btn").size, :<=, 3
      assert_operator css_select(row, ".btn--primary").size, :<=, 1
    end
  end

  test "version c: archiving from a panel archives the project and comes back" do
    patch archive_project_path(@sent_back)
    assert_redirected_to projects_path
    follow_redirect!
    assert_select "details.ov-archived summary", text: /Archived \(2\)/
  end

  # --- the tidy copy ---

  test "no version says that time only counts on the active project or uses crew" do
    %w[a b c].each do |variant|
      overview(variant)
      assert_no_match(/only counts|only on your active|crew/i, response.body)
    end
  end
end
