require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# "Add a project" is one small button with no form: it makes a project with no name and no Hackatime link at once. Linking a Hackatime
# project (a modal, and a plain page) is picking from Hackatime's list, and the project takes its name from the one picked.
class ProjectModalTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include HackatimeHelper

  FRAME = { "Turbo-Frame" => "new_project" }.freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.projects.destroy_all
    @other = users(:new_user)
    @theirs = make_project(@other, name: "Secret Plans", hackatime: "secret-hackatime")
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    Ships::Config.reset!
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

  def mine = Project.where(user_id: @user.id)

  def create(name: "Space Farm", token: SecureRandom.hex(8), headers: {}, **extra)
    post projects_path, params: { project: { name: name }, form_token: token }.merge(extra), headers: headers
  end

  def create(token: nil, headers: {}, **extra)
    params = extra.dup
    params[:form_token] = token if token
    post projects_path, params: params, headers: headers
  end

  test "the dashboard and the projects page carry the empty dialog; the add button is a small secondary POST button, not a link to a form" do
    get dashboard_path
    assert_select "dialog.modal[data-controller=modal][aria-labelledby=modal-title] turbo-frame#new_project", 1
    assert_select "form.stage__add-form[action=?][method=post] button.btn--sm.btn--ghost", projects_path, text: "Add a project"
    assert_select ".stage a.stage__cta", text: "Add a project", count: 0
    get projects_path
    assert_select "form[action=?] button", projects_path, text: "Add a project", minimum: 1
  end

  test "the dashboard never asks Hackatime for anything once a project is linked" do
    make_project(@user, name: "Space Farm", hackatime: "space-farm")
    fake = serve_projects([ "space-farm" ])
    get dashboard_path
    assert_response :success
    assert_empty fake.requests
  end

  test "a frame request never renders the dialog again" do
    get dashboard_path, headers: FRAME
    assert_select "dialog.modal", 0
  end

  test "Add a project makes a nameless, unlinked project at once; it shows as Your project" do
    assert_difference -> { @user.projects.count }, 1 do
      create(return_to: "dashboard")
    end
    assert_redirected_to dashboard_path
    project = mine.sole
    assert_equal [ "", "undecided", true ], [ project.name, project.kind, project.active? ]
    assert_empty project.hackatime_links
    follow_redirect!
    assert_select ".flash", /Your project was added\. Link a Hackatime project so your coding time counts\. It is your active project/
    assert_select ".stage__project-name", "Your project"
    get projects_path
    assert_select ".project__name", "Your project"
  end

  test "added from the projects page it lands on the projects page" do
    create
    assert_redirected_to projects_path
  end

  test "a second project says the first is still active" do
    make_project(@user, name: "Pocket Pets", hackatime: "pocket")
    create(return_to: "dashboard")
    follow_redirect!
    assert_select ".flash", /Pocket Pets is still your active project\.\s+Make it active/
    assert_select ".flash .visually-hidden", /Your project/
  end

  test "the dashboard's Add a project button is gone at the project limit" do
    Project::MAX_PER_USER.times { |index| make_project(@user, name: "P#{index}", hackatime: "h#{index}") }
    get dashboard_path
    assert_select "form.stage__add-form", 0
  end

  test "the same click posted twice with a token creates one project" do
    create(token: "abc123")
    assert_difference -> { mine.count }, 0 do
      create(token: "abc123")
    end
    assert_equal 1, mine.count
  end

  test "the 10 project limit applies and says so in a banner" do
    Project::MAX_PER_USER.times { |i| Project.create!(user: @user, name: "P#{i}") }
    create
    assert_response :see_other
    follow_redirect!
    assert_select ".flash", /up to 10 projects/
  end

  test "a name that is too long is refused in a banner and creates nothing" do
    assert_no_difference -> { mine.count } do
      create(project: { name: "x" * 61 })
    end
    follow_redirect!
    assert_select ".flash", /Name is too long/
  end

  # --- linking ---

  test "with no project, the link page shows the picker only, and linking makes the project named from Hackatime" do
    serve_projects([ "space-farm" ])
    get link_projects_path, headers: FRAME
    assert_select "turbo-frame#new_project h2#modal-title", "Link your Hackatime project"
    assert_select "form[action=?]", link_projects_path
    assert_select "input[name='project[name]']", 0
    assert_select "input#hackatime_project", 0, "no typed-name field"
    assert_select "input[type=checkbox][value='space-farm']", 1
    assert_difference -> { mine.count }, 1 do
      patch link_projects_path, params: { hackatime_link: { hackatime_projects: [ "space-farm" ] } }
    end
    assert_redirected_to dashboard_path
    assert_equal "space-farm", mine.sole.name
    assert_equal [ "space-farm" ], mine.sole.hackatime_project_names
  end

  test "linking with none picked says so and makes nothing" do
    serve_projects([ "space-farm" ])
    assert_no_difference -> { mine.count } do
      patch link_projects_path, params: { hackatime_link: { hackatime_projects: [] } }
    end
    assert_response :unprocessable_content
    assert_select "[role=alert]", /Pick a Hackatime project/
  end

  test "an existing nameless project takes the name of the Hackatime project linked; a name the person gave stays" do
    serve_projects([ "alpha", "beta" ])
    nameless = make_project(@user, name: "", hackatime: nil)
    patch link_project_path(nameless), params: { hackatime_link: { hackatime_projects: [ "alpha" ] } }
    assert_equal "alpha", nameless.reload.name
    named = make_project(@user, name: "Mine", hackatime: nil)
    patch link_project_path(named), params: { hackatime_link: { hackatime_projects: [ "beta" ] } }
    assert_equal "Mine", named.reload.name
  end

  test "the link modal for a project loads the picker as a frame, with no name field and no editor setup" do
    project = make_project(@user, name: "", hackatime: nil)
    serve_projects([ "space-farm" ])
    get link_project_path(project), headers: FRAME
    assert_select "turbo-frame#new_project h2#modal-title", "Link your Hackatime project"
    assert_select "form[action=?]", link_project_path(project)
    assert_select "input[name='project[name]']", 0
    assert_select "[data-controller=onboarding-editor]", 0
    get link_project_path(project)
    assert_select "h1#modal-title", "Link your Hackatime project"
  end

  test "with nothing to pick the page says to code first and offers no typed field" do
    serve_projects([])
    get link_projects_path
    assert_select "input#hackatime_project", 0
    assert_select "summary[aria-disabled=true]", "Nothing to choose yet"
    assert_select "#hackatime-projects-hint", /No Hackatime projects to pick yet/
  end

  test "with Hackatime not connected the page links to Settings" do
    get link_projects_path
    assert_select "#hackatime-projects-hint a[href=?]", settings_path(back: "link", anchor: "hackatime")
  end

  test "a Hackatime project already on another of their projects is refused with a plain sentence" do
    make_project(@user, name: "Other", hackatime: "taken")
    serve_projects([ "taken" ])
    mine_nameless = make_project(@user, name: "", hackatime: nil)
    patch link_project_path(mine_nameless), params: { hackatime_link: { hackatime_projects: [ "taken" ] } }
    assert_response :unprocessable_content
    assert_select "[role=alert]", /taken is already linked to Other/
  end

  test "someone else's project cannot be opened in the link modal" do
    get link_project_path(@theirs), headers: FRAME
    assert_response :not_found
  end

  test "a frame request does not use up the flash a redirect left for the full page" do
    create(return_to: "dashboard")
    get dashboard_path, headers: FRAME
    get dashboard_path
    assert_select ".flash", /Your project was added/
  end

  test "pages with the modal carry no inline styles or scripts" do
    serve_projects([ "alpha" ])
    [ dashboard_path, projects_path, link_projects_path ].each do |path|
      get path
      assert_select "[style]", 0, path
      assert_select "script:not([src]):not([nonce])", 0, path
    end
  end
end
