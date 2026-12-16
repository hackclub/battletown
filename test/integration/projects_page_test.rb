require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"

# The projects page (app/views/projects/index.html.erb, projects/overviews): one list, the checked radio is the active project and saves at once.
class ProjectsPageTest < ActionDispatch::IntegrationTest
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
    @tetris = make_project(@user, name: "Old Tetris Clone", hackatime: "tetris")
    as_admin(@user)
  end

  def page = get(projects_path) && response.body
  def primaries = css_select(".btn[data-variant=primary]")

  test "the page has the heading, the one lead line, a New project pop-up link and the modal once, in the narrow page column" do
    page
    assert_select ".container.container--narrow.projects--narrow"
    assert_select "h1", "Your projects"
    assert_select "p.lead", "Your active project is the one your dashboard follows."
    assert_select "a.btn[href=?][data-turbo-frame=new_project]", new_project_path, text: /New project/
    assert_select "dialog[aria-labelledby=modal-title]", 1
  end

  test "with one project the lead line is not shown and the project is marked with the Active badge" do
    @user.projects.where.not(id: @active.id).destroy_all
    page
    assert_select "p.lead", 0
    assert_no_match(/dashboard follows/, response.body)
    assert_select ".badge[data-variant=primary]", text: "Active", count: 1
    assert_select ".ov-name", text: /Space Farm/
  end

  test "every name link ends in a chevron that stays with the name's last characters" do
    page
    assert_select "a.ov-name .ov-name__end .ov-name__go[data-icon-box] svg.icon", minimum: 3
  end

  test "the page behind a pop-up has no modal of its own, so a saved project becomes a normal visit" do
    get projects_path, headers: { "Turbo-Frame" => "new_project" }
    assert_select "dialog[aria-labelledby=modal-title]", 0, "a frame response must not hold the frame the pop-up loads into"
  end

  test "the page shows only one primary button, the active project's next step" do
    page
    assert_equal 1, primaries.size
    assert_equal "Ship", primaries.first.text.squish
  end

  test "every project is an ordinary row: there is no archived fold and no way to archive" do
    page
    assert_select "li.ov-row", 5
    assert_select ".ov-name", text: "Old Tetris Clone"
    assert_select "details", 0
    assert_no_match(/archiv/i, response.body)
  end

  test "a project's name links to its page and the rows show the one fact" do
    page
    assert_includes response.body, "3h 05m not shipped yet"
    assert_includes response.body, "Changes needed"
    assert_includes response.body, "No Hackatime project yet"
    assert_select "a[href=?]", edit_project_path(@bare)
  end

  test "a rejected project is shown as Rejected with no way to make it active" do
    page
    assert_select ".badge", text: "Rejected", minimum: 1
    assert_select "form[action=?]", activate_project_path(@closed), 0
    assert_select "input[type=radio][value=?]", @closed.id.to_s, 0
  end

  test "no project facts that belong on the project's page appear on the page" do
    page
    assert_select ".chip-name", 0
    assert_select ".project__ships", 0
    assert_not_includes response.body, "Type:"
  end

  test "the empty user sees one card and New project as the one primary button" do
    Project.where(user_id: @user.id).destroy_all
    page
    assert_select ".empty header h2", "No projects yet"
    assert_equal 1, primaries.size
    assert_select ".btn[data-variant=primary][data-turbo-frame=new_project]", text: /New project/
  end

  test "at the project limit the button is one plain line" do
    (Project::MAX_PER_USER - @user.projects.count).times { |i| Project.create!(user: @user, name: "Extra #{i}", kind: "game") }
    page
    assert_select "a[href=?]", new_project_path, 0
    assert_select ".projects-header__text p.projects-limit", "You have #{Project::MAX_PER_USER} projects, the most you can have. To add another, open a project and delete it."
  end

  test "deleting a project that is not active leaves the active project alone, and the active one hands over" do
    delete project_path(@bare)
    assert_equal @active.id, @user.reload.active_project.id
    delete project_path(@tetris)
    assert_equal @active.id, @user.reload.active_project.id
    assert_predicate @active.reload, :deletable?
    delete project_path(@active)
    assert_not_equal @active.id, @user.reload.active_project&.id
    assert @user.active_project.present?, "another project takes over"
  end

  test "the Hackatime suggestions note and the approved-coins note still show above the list" do
    @active.link_suggestions.create!(hackatime_project: "other-thing")
    @bare.hackatime_links.create!(user_id: @user.id, hackatime_project: "wb", link_method: "manual")
    code(@user, @today - 8, 600, hackatime: "wb")
    approved = submit_ship(@bare)
    approved.update_columns(status: "approved", approved_seconds: approved.coded_seconds, reviewed_at: Time.current)
    page
    assert_select ".projects-suggest"
  end

  test "the old version switch does nothing: no parameter, no picker" do
    get projects_path(overview: "a")
    assert_select "form.ov-choose input[type=radio]", 4
    assert_select "li.ov-row", 5
    assert_select ".variant-bar, [data-controller=variant-bar]", 0
    assert_no_match(/Versions/, response.body)
    assert_nil cookies[:project_variant_overview]
  end

  test "a radio group with a legend, the active project checked, saving at once" do
    page
    assert_select "form.ov-choose[action=?][method=post][data-controller=change-submit]", active_projects_path do
      assert_select "input[name=_method][value=patch]"
      assert_select "fieldset legend", "Active project"
      assert_select "input[type=radio][name=project_id]", 4 # no radio for the rejected one
      assert_select "input[type=radio][checked][value=?]", @active.id.to_s
      assert_select "input[type=radio][checked]", 1
      assert_select "noscript", /Save/
    end
  end

  test "the name is a link outside the radio's label" do
    page
    assert_select "label.ov-pick a", 0
    assert_select "li.ov-row a.ov-name[href=?]", edit_project_path(@sent_back)
    assert_select "label[for=ov-pick-#{@sent_back.id}]"
  end

  test "only the active row and an urgent row show a step; only the active one's is primary" do
    page
    assert_select "li.ov-row a.btn", 2 # Space Farm (active, Ship) and Pixel Dungeon (Fix and ship again); the others show none
    assert_select "li.ov-row a.btn[data-variant=primary]", 1
    assert_select "li.ov-row a.btn", text: "Fix and ship again"
    assert_no_match(/Link a Hackatime project/, response.body)
  end

  test "rows stay in the order the projects were made, whichever is active" do
    ids = -> { page && css_select("li.ov-row input[type=radio]").map { |input| input["value"].to_i } }
    before = ids.call
    assert_equal [ @active, @sent_back, @bare, @tetris ].map(&:id), before # the rejected project has no radio
    patch active_projects_path, params: { project_id: @bare.id }
    assert_equal before, ids.call
    assert_select "input[type=radio][checked][value=?]", @bare.id.to_s
    assert_equal [ @active, @sent_back, @bare, @closed, @tetris ].map(&:id), Projects::Overview.for(@user.reload).rows_by_age.map { |row| row.project.id }
  end

  test "a line says choosing saves, hidden until the script that does it has loaded" do
    page
    assert_select "fieldset legend", "Active project"
    assert_select "fieldset p.ov-hint[hidden][data-change-submit-target=hint]", "Choosing one saves right away."
    assert_select "noscript", /Save/
  end

  test "with one project there is no radio" do
    @user.projects.where.not(id: @active.id).destroy_all
    page
    assert_select "input[type=radio]", 0
    assert_select "form.ov-choose", 0
    assert_select "li.ov-row", 1
    assert_select "li.ov-row .badge[data-variant=primary]", "Active"
  end

  test "the page does not say that time only counts on the active project or use crew" do
    page
    assert_no_match(/only counts|only on your active|crew/i, response.body)
  end
end
