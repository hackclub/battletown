require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# "Add a project" is a modal (a native <dialog> with one Turbo Frame, loaded from /projects/new) that asks only for a name and the Hackatime
# projects; with no JavaScript the same form is the /projects/new page. The rest of a project's details are filled in on the edit page or
# at ship (project_details_form_test.rb).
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

  # --- the modal on the pages that open it ---

  test "the dashboard and the projects page carry the empty dialog and the buttons that open it" do
    get dashboard_path
    assert_select "dialog.modal[data-controller=modal][aria-labelledby=modal-title] turbo-frame#new_project", 1
    assert_select "dialog.modal .modal__loading", /Loading/
    assert_select ".stage a.stage__cta[data-turbo-frame=new_project][href=?]", new_project_path(return_to: "dashboard"), text: "Add a project"
    get projects_path
    assert_select "dialog.modal turbo-frame#new_project", 1
    assert_select "a[data-turbo-frame=new_project][href=?]", new_project_path, text: "Add a project", minimum: 1
  end

  test "the dashboard never asks Hackatime for anything: the dialog is empty until it is opened" do
    fake = serve_projects([ "space-farm" ])
    get dashboard_path
    assert_response :success
    assert_empty fake.requests_for("GET", "/api/v1/authenticated/projects")
  end

  test "a frame request never renders the dialog again (so a saved project's redirect is seen as a missing frame)" do
    get dashboard_path, headers: FRAME
    assert_select "dialog.modal", 0
    get projects_path, headers: FRAME
    assert_select "dialog.modal", 0
  end

  # --- the form, as a modal and as a page ---

  test "loaded into the modal it is just the frame: a title, the name and the Hackatime projects" do
    serve_projects([ "alpha", "beta" ])
    get new_project_path(return_to: "dashboard"), headers: FRAME
    assert_response :success
    assert_select "turbo-frame#new_project.modal__body h2#modal-title", "Add a project"
    assert_select "h1", 0
    assert_select "header.site-header", 0, "the frame layout has no site chrome"
    visible = css_select("form input:not([type=hidden]):not([type=search]), form select, form textarea").map { |field| field["name"] }
    assert_equal [ "project[name]", "hackatime_link[hackatime_projects][]", "hackatime_link[hackatime_projects][]" ], visible
    assert_select "input#project_name[autofocus][aria-required=true][maxlength='60']"
    assert_select "[data-controller=multi-select]", 1
    assert_select "input[type=hidden][name=return_to][value=dashboard]", 1
    assert_select "input[type=hidden][name=form_token]", 1
    assert_select "input[name='hackatime_link[offered]']", 0, "no list-offered marker any more: a pick is never required"
    assert_select "button[data-turbo-submits-with]", text: "Add project"
    assert_select "a[data-action='click->modal#close']", text: "Cancel"
    assert_select "select, textarea, input[name='project[repo_url]'], input[name='project[idea]']", 0
  end

  test "without JavaScript it is a normal page with the same two questions" do
    get new_project_path
    assert_response :success
    assert_select "h1#modal-title", "Add a project"
    assert_select "turbo-frame", 0, "no frame on the page: a plain form that posts and redirects"
    assert_select "form[action=?] input#project_name", projects_path
    assert_select "a[href=?]", projects_path, text: "Cancel"
    assert_select "select, textarea", 0
  end

  test "with Hackatime unreachable the dropdown is switched off and says so, with a way to try again; nothing is required" do
    serve_projects([], status: 500)
    get new_project_path(return_to: "dashboard"), headers: FRAME
    assert_select "[data-controller=multi-select][data-multi-select-disabled-value=true] summary[aria-disabled=true]", "Couldn't load your Hackatime projects"
    assert_select "#hackatime-projects-hint", /didn't answer/
    assert_select "#hackatime-projects-hint a[href=?]", new_project_path(return_to: "dashboard", retried: 1), text: "Try again"
    assert_select "input[name='hackatime_link[hackatime_project]']", 0
    assert_select "input[name='hackatime_link[hackatime_projects][]']", 0
    assert_select "input[required]", 0
  end

  test "with Hackatime not connected the dropdown is switched off and links to Settings, not 'couldn't load'" do
    get new_project_path, headers: FRAME
    assert_select "summary[aria-disabled=true][aria-describedby=hackatime-projects-hint]", "Connect Hackatime to choose projects"
    assert_select "#hackatime-projects-hint", /isn't connected yet/
    assert_select "#hackatime-projects-hint", { text: /couldn't load/, count: 0 }
    assert_select "#hackatime-projects-hint a[href=?][data-turbo-frame=_top]", settings_path(back: "new", anchor: "hackatime"), text: "Connect Hackatime in Settings"
    assert_select "input[name='hackatime_link[hackatime_project]']", 0
  end

  test "the link modal has a gap under its heading (one stack) and focuses the name field" do
    project = make_project(@user, name: "Space Farm", hackatime: nil)
    get link_project_path(project), headers: FRAME
    assert_select "turbo-frame#new_project > .stack > header.modal__header", 1
    assert_select "input#project_name[autofocus]", 1
  end

  test "the list says which time counts when the program has a cutoff" do
    serve_projects([ "alpha" ])
    Ships::Config.instance_variable_set(:@current, Ships::Config.current.with(project_time_from: Date.new(2026, 11, 23)))
    get new_project_path, headers: FRAME
    assert_select "#hackatime-rules-hint", /Only time you code from Nov 23 on counts toward a ship\./
  end

  test "the list explains the search and why a project may be missing" do
    serve_projects([ "alpha" ])
    get new_project_path, headers: FRAME
    assert_select "#hackatime-rules-hint", /One you already linked to another of your projects isn't listed/
  end

  # --- creating ---

  test "a name alone makes a project: active when it is the first, 303 to the projects page" do
    assert_difference -> { @user.projects.count }, 1 do
      create
    end
    assert_response :see_other
    assert_redirected_to projects_path
    project = mine.sole
    assert_equal [ "Space Farm", "undecided", true ], [ project.name, project.kind, project.active? ]
    assert_nil project.repo_url
    follow_redirect!
    assert_select ".flash", /Space Farm added\. Link a Hackatime project so your coding time counts\. It is your active project/
  end

  test "added from the dashboard it lands back on the dashboard, with a note about the rest" do
    create(return_to: "dashboard", hackatime_link: { hackatime_project: "space-farm" })
    assert_redirected_to dashboard_path
    follow_redirect!
    assert_select ".flash", /Space Farm added\. It is your active project\. Add its GitHub link and a few words about it before you ship/
    assert_select ".stage__details a[href=?]", edit_project_path(mine.sole), text: "Add details"
  end

  test "a second project added from the dashboard says the first is still active, and the dashboard names the active one" do
    make_project(@user, name: "Pocket Pets", hackatime: "pocket")
    create(name: "Snake Battle", return_to: "dashboard", hackatime_link: { hackatime_project: "snake" })
    assert_redirected_to dashboard_path
    assert_not Project.find_by!(name: "Snake Battle").active?
    follow_redirect!
    assert_select ".flash", /\ASnake Battle added\. Pocket Pets is still your active project\.\s+Make it active/
    assert_select ".flash form[action=?][method=post] input[name=_method][value=patch]", activate_project_path(Project.find_by!(name: "Snake Battle")), 1, "a PATCH to the card's own make-active route"
    assert_select ".flash button", /Make it active/
    assert_select ".flash .visually-hidden", /Snake Battle/
    assert_select ".stage__project .stage__project-name", "Pocket Pets"
    assert_select ".stage__project a[href=?]", projects_path, text: "Your projects"
    assert_select ".stage__project a[data-turbo-frame=new_project][href=?]", new_project_path(return_to: "dashboard"), text: "Add a project"
    assert_select ".stage__details", /about Pocket Pets before you ship/
  end

  test "added from the projects page, the note points at the button below" do
    make_project(@user, name: "Pocket Pets", hackatime: "pocket")
    create(name: "Snake Battle")
    follow_redirect!
    assert_select ".flash", /Pocket Pets is still your active project\.\s+Make it active/
  end

  test "the dashboard's Add a project link is gone at the project limit" do
    Project::MAX_PER_USER.times { |index| make_project(@user, name: "P#{index}", hackatime: "h#{index}") }
    get dashboard_path
    assert_select ".stage__project a[href=?]", projects_path
    assert_select ".stage__project a[data-turbo-frame=new_project]", 0
  end

  test "with no Hackatime project linked the dashboard shows one next step (Link), not the details nudge as well" do
    create(return_to: "dashboard")
    follow_redirect!
    assert_select ".stage a.stage__cta[href=?]", link_project_path(mine.sole), text: /Link/
    assert_select ".stage__details", 0
  end

  test "a whitespace-only name says it can't be blank, and the name field is marked invalid" do
    create(name: "   ", headers: FRAME)
    assert_response :unprocessable_content
    assert_select ".projects-errors li", "Name can't be blank"
    assert_select "input[name='project[name]'][aria-invalid=true][aria-describedby~=project-errors]", 1
    assert_select ".projects-errors li[data-field=name]", 1, "each line knows its field, so the page can drop it once that field is fixed"
    assert_select "form[data-controller=stale-errors][data-action*='input->stale-errors#fixed']", 1
  end

  test "the page's back link goes where Cancel goes" do
    get new_project_path(return_to: "dashboard")
    assert_select ".projects-back a[href=?]", dashboard_path
    assert_select ".projects-actions a[href=?]", dashboard_path, text: "Cancel"
  end

  test "only the two known landing places are honoured" do
    create(return_to: "https://evil.example")
    assert_redirected_to projects_path
    create(name: "Second", return_to: "//evil.example")
    assert_redirected_to projects_path
  end

  test "the Hackatime projects ticked are linked in the same save" do
    serve_projects([ "space-farm", "space-farm-api", "other" ])
    create(hackatime_link: { hackatime_projects: [ "space-farm", "space-farm-api" ] })
    assert_response :see_other
    assert_equal [ "space-farm", "space-farm-api" ], mine.sole.hackatime_project_names
    assert_equal [ "manual" ], mine.sole.hackatime_links.pluck(:link_method).uniq
  end

  test "no Hackatime project ticked still creates the project; the banner says to link one" do
    serve_projects([ "space-farm" ])
    assert_difference -> { @user.projects.count }, 1 do
      create
    end
    assert_response :see_other
    assert_equal 0, mine.sole.hackatime_links.count
    follow_redirect!
    assert_select ".flash", /Space Farm added\. Link a Hackatime project so your coding time counts\./
  end

  test "the form has one primary Add project button, no second one and no link-later wording" do
    serve_projects([ "space-farm" ])
    get new_project_path, headers: FRAME
    assert_select "turbo-frame#new_project .projects-actions button", 1
    assert_select "turbo-frame#new_project .projects-actions button", "Add project"
    assert_select "button[name=link_later]", 0
    assert_not_includes response.body, "link one later"
    assert_select "#hackatime-projects-hint[data-multi-select-empty-hint]", /Choose the Hackatime projects you code this in so your time counts\. You can do this later\./
    assert_select "label[for=project_name]", "Project name (required)"
    assert_select "input#hackatime-filter[placeholder='Search your Hackatime projects']", 1
    assert_select "label.visually-hidden[for=hackatime-filter]", "Search your Hackatime projects"
  end

  test "an empty name and a spaces-only name get the same words in the same box" do
    create(name: "", headers: FRAME)
    assert_response :unprocessable_content
    assert_select ".projects-errors .alert__title", "One thing to fix"
    assert_select ".projects-errors li", "Name can't be blank"
    create(name: "   ", headers: FRAME)
    assert_response :unprocessable_content
    assert_select ".projects-errors .alert__title", "One thing to fix"
    assert_select ".projects-errors li", "Name can't be blank"
  end

  test "several problems say a few things to fix" do
    other = make_project(@user, name: "Other", hackatime: "taken")
    create(name: "", hackatime_link: { hackatime_project: "taken" }, headers: FRAME)
    assert_response :unprocessable_content
    assert_select ".projects-errors .alert__title", "A few things to fix"
    assert_select ".projects-errors li", 2
    assert other.reload.persisted?
  end

  test "with no list on offer (no Hackatime, nothing coded) creating needs nothing but the name" do
    create(hackatime_link: { hackatime_project: "" })
    assert_response :see_other
    assert_equal 1, @user.projects.count
  end

  test "a typed name when the list was not available is linked" do
    serve_projects([], status: 500)
    create(hackatime_link: { hackatime_project: " typed-name " })
    assert_equal [ "typed-name" ], mine.sole.hackatime_project_names
  end

  test "a bad name comes back as 422 inside the frame, keeps what was typed and the ticks, and creates nothing" do
    serve_projects([ "alpha", "beta" ])
    assert_no_difference -> { Project.count } do
      create(name: "x" * 61, hackatime_link: { hackatime_projects: [ "beta" ] }, return_to: "dashboard", headers: FRAME)
    end
    assert_response :unprocessable_content
    assert_select "turbo-frame#new_project [role=alert] li", /Name/
    assert_select "input#project_name[aria-invalid=true]", 1
    assert_select "input#hackatime-option-1[checked]", 1
    assert_select "input#hackatime-option-0[checked]", 0
    assert_select "input[type=hidden][name=return_to][value=dashboard]", 1
    assert_select "[data-controller=focus-errors] [role=alert]", 1
  end

  test "a Hackatime project already on another of their projects is refused with a plain sentence" do
    other = make_project(@user, name: "Other", hackatime: "taken")
    create(name: "New", hackatime_link: { hackatime_project: "taken" })
    assert_response :unprocessable_content
    assert_select "[role=alert] li", /taken is already linked to #{other.name}/
    assert_equal [ other.id ], mine.pluck(:id)
  end

  test "the same form posted twice creates one project" do
    token = SecureRandom.hex(8)
    assert_difference -> { @user.projects.count }, 1 do
      create(token: token)
      create(token: token)
    end
    assert_response :see_other
    follow_redirect!
    assert_select ".flash", /already added/
    create(token: SecureRandom.hex(8))
    assert_equal 2, @user.projects.count, "a new form is a new project"
  end

  test "a failed post does not use up the form's token" do
    token = SecureRandom.hex(8)
    create(name: "", token: token)
    assert_response :unprocessable_content
    create(name: "Fixed", token: token)
    assert_response :see_other
    assert_equal [ "Fixed" ], mine.pluck(:name)
  end

  test "the 10 project limit applies in the modal too" do
    Project::MAX_PER_USER.times { |i| Project.create!(user: @user, name: "P#{i}") }
    create(headers: FRAME)
    assert_response :unprocessable_content
    assert_select "[role=alert]", /up to 10 projects/
  end

  test "the link modal: the dashboard's Link button loads the short page as a frame" do
    project = make_project(@user, name: "Space Farm", hackatime: nil)
    serve_projects([ "space-farm" ])
    get link_project_path(project), headers: FRAME
    assert_select "turbo-frame#new_project h2#modal-title", "Link your Hackatime projects"
    assert_select "h1", 0
    assert_select "form[action=?]", link_project_path(project)
    get link_project_path(project)
    assert_select "h1#modal-title", "Link your Hackatime projects"
    assert_select "turbo-frame", 0
  end

  test "someone else's project cannot be opened in the link modal" do
    get link_project_path(@theirs), headers: FRAME
    assert_response :not_found
  end

  test "a frame request does not use up the flash a redirect left for the full page" do
    create(return_to: "dashboard")
    get dashboard_path, headers: FRAME
    get dashboard_path
    assert_select ".flash", /Space Farm added/
  end

  test "pages with the modal carry no inline styles or scripts" do
    serve_projects([ "alpha" ])
    [ dashboard_path, projects_path, new_project_path ].each do |path|
      get path
      assert_select "[style]", 0, path
      assert_select "script:not([src]):not([nonce])", 0, path
    end
  end
end
