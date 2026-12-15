require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# Making a project from /projects/new (a name, Hackatime projects, or both), choosing the active project by hand, and the one-time notice
# after the app changed it by itself.
class ProjectsNewTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include HackatimeHelper

  FRAME = { "Turbo-Frame" => "new_project" }.freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.projects.destroy_all
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    stop_fake_hackatime
  end

  def serve_projects(names)
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => names.map { |name| { "name" => name, "total_seconds" => 60 } } } ] }
    connect_hackatime(@user)
    fake
  end

  def mine = Project.where(user_id: @user.id)

  # --- the form ---

  test "the page has a name and the Hackatime picker, nothing else, and says a project can be linked later" do
    serve_projects([ "alpha", "beta" ])
    get new_project_path
    assert_response :success
    assert_select "form[action=?]", projects_path
    assert_select "input[name='project[name]']", 1
    assert_select "input[type=checkbox][value]", 2
    assert_select "input[type=checkbox][checked]", 0, "two candidates: nothing is pre-ticked"
    assert_select "select, textarea, input[name='project[repo_url]'], input[name='project[idea]']", 0
    assert_match(/linked later, once you have coded on it/, response.body)
  end

  test "a single Hackatime candidate is pre-ticked" do
    serve_projects([ "only-one" ])
    get new_project_path
    assert_select "input[type=checkbox][value='only-one'][checked]", 1
  end

  test "inside the modal frame it is the same form in the frame" do
    serve_projects([ "alpha" ])
    get new_project_path, headers: FRAME
    assert_select "turbo-frame#new_project h2#modal-title", "New project"
    assert_select "turbo-frame#new_project form[action=?]", projects_path
  end

  # --- creating ---

  test "a name alone makes the project, which is active when it is the first, and says only that it was added" do
    assert_difference -> { mine.count }, 1 do
      post projects_path, params: { project: { name: "Space Farm" } }
    end
    assert_redirected_to projects_path
    assert_equal "Added Space Farm.", flash[:notice]
    assert mine.sole.active?
    assert_empty mine.sole.hackatime_links
  end

  test "Hackatime projects alone make a project named from the first one" do
    post projects_path, params: { project: { name: "" }, hackatime_link: { hackatime_projects: [ "moon-base", "moon-api" ] } }
    project = mine.sole
    assert_equal "moon-base", project.name
    assert_equal [ "moon-base", "moon-api" ], project.hackatime_project_names
    assert_equal "Added moon-base.", flash[:notice]
  end

  test "a second project is not made active, and the notice says when it will be" do
    make_project(@user, name: "First", hackatime: "first")
    post projects_path, params: { project: { name: "Second" } }
    second = mine.find_by!(name: "Second")
    assert_not second.active?
    assert_equal "Added Second. It becomes your active project when you start coding on it.", flash[:notice]
  end

  test "neither a name nor a Hackatime project shows the error beside the form and makes nothing" do
    serve_projects([ "alpha", "beta" ])
    assert_no_difference -> { mine.count } do
      post projects_path, params: { project: { name: "  " }, hackatime_link: { hackatime_projects: [] } }
    end
    assert_response :unprocessable_content
    assert_select "[role=alert]", /Give it a name or pick a Hackatime project/
    assert_select "input[type=checkbox][value]", 2
  end

  test "a failed save keeps what was typed and ticked" do
    other = make_project(@user, name: "Other", hackatime: "taken")
    serve_projects([ "alpha", "beta" ])
    post projects_path, params: { project: { name: "x" * 61 }, hackatime_link: { hackatime_projects: [ "beta" ] } }
    assert_response :unprocessable_content
    assert_select "input[name='project[name]'][value=?]", "x" * 61
    assert_select "input[type=checkbox][value='beta'][checked]", 1
    assert_select "input[type=checkbox][value='alpha'][checked]", 0
    assert_equal [ other ], mine.to_a
  end

  test "an empty save shows the message beside the name field, marks the field and keeps the other errors out of a separate box" do
    post projects_path, params: { project: { name: "" } }
    assert_response :unprocessable_content
    assert_select "input[name='project[name]'][autofocus][aria-invalid=true][aria-describedby~=project-name-error]"
    assert_select "p#project-name-error[role=alert]", "Give it a name or pick a Hackatime project."
    assert_select "#project-errors", 0
  end

  test "the name field takes focus, in the pop-up and on the page, and the page heading is the standard page header" do
    get new_project_path
    assert_select "input[name='project[name]'][autofocus]"
    assert_select "header.page-header:not(.modal__header) h1", "New project"
    get new_project_path, headers: FRAME
    assert_select "input[name='project[name]'][autofocus]"
    assert_select "header.page-header.modal__header h2.modal__title", "New project"
  end

  test "at the project limit the page says so and has no form, and posting is refused" do
    Project::MAX_PER_USER.times { |i| Project.create!(user: @user, name: "P#{i}", kind: "game") }
    get new_project_path
    assert_response :success
    assert_select "form[action=?]", projects_path, 0
    assert_match(/the most you can have\. To add another, open a project and archive or delete it\./, response.body)
    assert_no_difference -> { mine.count } do
      post projects_path, params: { project: { name: "One too many" } }
    end
    assert_response :unprocessable_content
  end

  # --- Make active ---

  test "Make active returns to the projects page by default and to the dashboard on request, and records the choice" do
    first = make_project(@user, name: "First", hackatime: "first")
    second = make_project(@user, name: "Second", hackatime: "second")
    patch activate_project_path(second)
    assert_redirected_to projects_path
    assert_equal "Second is now your active project.", flash[:notice]
    assert second.reload.active?
    assert @user.reload.active_project_chosen_at
    patch activate_project_path(first), params: { return_to: "dashboard" }
    assert_redirected_to dashboard_path
    patch activate_project_path(second), params: { return_to: "http://evil.example/" }
    assert_redirected_to projects_path
  end

  # --- the notice ---

  test "after an automatic switch the next page says so once, with a way back, and then never again" do
    first = make_project(@user, name: "First", hackatime: "first")
    second = make_project(@user, name: "Second", hackatime: "second")
    @user.update_columns(auto_switched_from_project_id: first.id, auto_switched_to_project_id: second.id, auto_switched_at: Time.current)
    second.make_active!
    get projects_path
    assert_select ".auto-switch-toast [role=status]", /Now on Second, because you started coding on it\./
    assert_select ".auto-switch-toast form[action=?] button", activate_project_path(first), "Back to First"
    assert_select ".auto-switch-toast form[action=?] input[name=return_to][value=projects]", activate_project_path(first)
    get projects_path
    assert_select ".auto-switch-toast", 0
    assert_nil @user.reload.auto_switched_to_project_id
  end

  test "both dashboards show it once with a way back to the dashboard" do
    first = make_project(@user, name: "First", hackatime: "first")
    second = make_project(@user, name: "Second", hackatime: "second")
    second.make_active!
    @user.update_columns(auto_switched_from_project_id: first.id, auto_switched_to_project_id: second.id, auto_switched_at: Time.current)
    get dashboard_path
    assert_select ".auto-switch-toast [role=status]", /Now on Second/
    assert_select ".auto-switch-toast input[name=return_to][value=dashboard]"
    get dashboard_path
    assert_select ".auto-switch-toast", 0
  end

  test "the redesigned dashboard shows it too, and the version switch places the entry stub" do
    first = make_project(@user, name: "First", hackatime: "first")
    second = make_project(@user, name: "Second", hackatime: "second")
    second.make_active!
    @user.update_columns(auto_switched_from_project_id: first.id, auto_switched_to_project_id: second.id, auto_switched_at: Time.current)
    Flipper.enable(:dashboard_v2)
    get dashboard_path
    assert_select ".auto-switch-toast [role=status]", /Now on Second/
    assert_match(/<!-- entry variant a -->/, response.body)
  ensure
    Flipper.disable(:dashboard_v2)
  end

  test "a frame response never uses the notice up, there is no way back to an archived project, and switching by hand drops it" do
    first = make_project(@user, name: "First", hackatime: "first")
    second = make_project(@user, name: "Second", hackatime: "second")
    second.make_active!
    @user.update_columns(auto_switched_from_project_id: first.id, auto_switched_to_project_id: second.id, auto_switched_at: Time.current)
    get new_project_path, headers: FRAME
    assert_equal second.id, @user.reload.auto_switched_to_project_id
    first.update_columns(status: "archived")
    get projects_path
    assert_select ".auto-switch-toast [role=status]", /Now on Second/
    assert_select ".auto-switch-toast form", 0
    @user.update_columns(auto_switched_from_project_id: first.id, auto_switched_to_project_id: second.id)
    patch activate_project_path(second)
    assert_nil @user.reload.auto_switched_to_project_id
  end

  # --- who may use the notice up ---

  def switched_to_second
    first = make_project(@user, name: "First", hackatime: "first")
    second = make_project(@user, name: "Second", hackatime: "second")
    second.make_active!
    @user.update_columns(auto_switched_from_project_id: first.id, auto_switched_to_project_id: second.id, auto_switched_at: Time.current)
    [ first, second ]
  end

  test "a background fetch and a prefetch neither show the notice nor use it up; the next real page still has it" do
    switched_to_second
    [ { "X-Background-Request" => "1" }, { "X-Sec-Purpose" => "prefetch" }, { "Sec-Purpose" => "prefetch" }, { "Purpose" => "prefetch" } ].each do |headers|
      get dashboard_path, headers: headers
      assert_select ".auto-switch-toast", 0
      get projects_path, headers: headers
      assert_select ".auto-switch-toast", 0
      assert_equal second_id, @user.reload.auto_switched_to_project_id, "#{headers} used the notice up"
    end
    get projects_path
    assert_select ".auto-switch-toast [role=status]", /Now on Second/
    assert_nil @user.reload.auto_switched_to_project_id
  end

  def second_id = mine.find_by!(name: "Second").id

  test "the notice sits right after the skip link, has one status copy, a dismiss button of its own and a visible name for the way back" do
    switched_to_second
    get projects_path
    assert_select "body > a.skip-link + .auto-switch-toast"
    assert_select ".auto-switch-toast [role=status]", 1
    assert_select ".auto-switch-toast button[aria-label=Dismiss][hidden]", 1
    assert_select ".auto-switch-toast form button", "Back to First"
  end

  test "when the old project was archived, rejected or deleted since, the sentence stands alone, with no button" do
    first, = switched_to_second
    first.update_columns(status: "archived")
    get projects_path
    assert_select ".auto-switch-toast [role=status]", /Now on Second/
    assert_select ".auto-switch-toast form", 0

    first.update_columns(status: "active")
    @user.update_columns(auto_switched_from_project_id: first.id, auto_switched_to_project_id: second_id)
    code(@user, Hours::Days.today(@user.time_zone) - 3, 1800, hackatime: "first")
    submit_ship(first).update_columns(status: "rejected", reviewed_at: Time.current, rejection_reason: "no")
    get projects_path
    assert_select ".auto-switch-toast [role=status]", /Now on Second/
    assert_select ".auto-switch-toast form", 0

    @user.update_columns(auto_switched_from_project_id: first.id, auto_switched_to_project_id: second_id)
    first.destroy!
    get projects_path
    assert_select ".auto-switch-toast [role=status]", /Now on Second/
    assert_select ".auto-switch-toast form", 0
  end
end
