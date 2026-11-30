require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# The Hackatime project control is ALWAYS the dropdown (projects/_hackatime_picker): a typed field is never rendered. When the list cannot be
# offered the same dropdown is switched off, with the reason inside it and under it. Checked on every page that has it: the Add a project modal
# and page, the link modal and page, the project's edit page and both ship page forms. (The old typed param is still accepted by the server:
# see project_link_test.rb and project_details_form_test.rb.)
class HackatimeDropdownTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include HackatimeHelper

  FRAME = { "Turbo-Frame" => "new_project" }.freeze
  D = ->(day) { Date.new(2026, 11, day) }

  STATES = {
    not_connected: { summary: "Connect Hackatime to choose projects", hint: /isn't connected yet, so we can't list your projects/, action: "Connect Hackatime in Settings" },
    unavailable: { summary: "Couldn't load your Hackatime projects", hint: /didn't answer just now/, action: "Try again" },
    empty: { summary: "Nothing to choose yet", hint: "No Hackatime projects to pick yet. Start building something with Hackatime running, then come back." }
  }.freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @user.projects.destroy_all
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

  # Puts Hackatime in one of the three states for the signed-in user.
  def hackatime_is(state, names: [])
    case state
    when :not_connected then nil
    when :unavailable then serve(names, status: 500)
    when :empty then serve([])
    when :ready then serve(names)
    end
  end

  def serve(names, status: 200)
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ status, { "projects" => names.map { |name| { "name" => name, "total_seconds" => 60 } } } ] }
    connect_hackatime(@user)
    fake
  end

  def assert_dropdown_off(state)
    expected = STATES.fetch(state)
    assert_select "[data-controller='multi-select'][data-multi-select-disabled-value=true][data-hackatime-picker-state=#{state}]", 1
    assert_select "details.multi__box--disabled > summary.multi__summary[aria-disabled=true][aria-describedby=hackatime-projects-hint]", expected[:summary]
    assert_select "#hackatime-projects-hint", expected[:hint]
    assert_select "#hackatime-projects-hint a", text: expected[:action] if expected[:action]
    assert_select "input[name='hackatime_link[hackatime_projects][]']", 0, "nothing to tick while it is off"
    assert_no_typed_field
  end

  def assert_dropdown_on
    assert_select "[data-controller='multi-select']:not([data-multi-select-disabled-value])", 1
    assert_select "summary[aria-disabled]", 0
    assert_select "input[name='hackatime_link[hackatime_projects][]']"
    assert_no_typed_field
  end

  def assert_no_typed_field
    assert_select "input[name='hackatime_link[hackatime_project]']", 0, "no typed Hackatime field is ever rendered"
    assert_select "#hackatime_project", 0
    assert_no_match(/type the name|type its name|Add another Hackatime project/i, response.body)
  end

  # --- the Add a project modal and page ---

  STATES.each_key do |state|
    test "Add a project, in the modal and as a page: #{state} shows the dropdown switched off" do
      hackatime_is(state)
      get new_project_path(return_to: "dashboard"), headers: FRAME
      assert_response :success
      assert_dropdown_off(state)
      assert_select "input[required]", 0, "the name is the only must"
      assert_select "a.btn[href=?]", new_project_path(return_to: "dashboard", retried: 1), text: "Try again" if state == :unavailable
      assert_select "a.btn[href=?][data-turbo-frame=_top]", settings_path(back: "new", anchor: "hackatime") if state == :not_connected
      assert_select "#hackatime-projects-hint", /You can add the project now and link Hackatime later/ unless state == :empty
      get new_project_path
      assert_dropdown_off(state)
    end

    test "Add a project: #{state}, the name alone still creates the project" do
      hackatime_is(state)
      assert_difference -> { @user.projects.count }, 1 do
        post projects_path, params: { project: { name: "Only A Name" } }
      end
      assert_empty @user.projects.find_by!(name: "Only A Name").hackatime_links
    end

    test "Add a project: #{state}, a failed save shows the same switched-off dropdown and keeps the name" do
      hackatime_is(state)
      post projects_path, params: { project: { name: "" } }
      assert_response :unprocessable_content
      assert_dropdown_off(state)
    end

    test "link page: #{state} shows the dropdown switched off with a clear message, and the button waits" do
      hackatime_is(state)
      get link_project_path(@project)
      assert_response :success
      assert_dropdown_off(state)
      assert_select ".projects-actions button[type=submit]", 0, "no faded, unexplained Link it: the reason and its button are in the form"
      assert_select "a.btn[href=?]", dashboard_path, text: "Close"
      get link_project_path(@project), headers: FRAME
      assert_dropdown_off(state)
    end

    test "link page: #{state}, a post with nothing chosen is still refused with the rule" do
      hackatime_is(state)
      patch link_project_path(@project), params: { project: { name: "Space Farm" } }
      assert_response :unprocessable_content
      assert_select ".alert--danger", /Add at least one Hackatime project/
      assert_dropdown_off(state)
      assert_equal 0, @project.hackatime_links.count
    end

    test "edit page: #{state} shows the dropdown switched off, and saving still works" do
      hackatime_is(state)
      get edit_project_path(@project)
      assert_response :success
      assert_dropdown_off(state)
      assert_select "a[href=?]", edit_project_path(@project, retried: 1), text: "Try again" if state == :unavailable
      patch project_path(@project), params: { project: { name: "Space Farm 2", kind: "game" }, hackatime_link: { managed: "1" } }
      assert_redirected_to projects_path
      assert_equal "Space Farm 2", @project.reload.name
    end

    test "ship page, details form: #{state} shows the dropdown switched off" do
      hackatime_is(state)
      get new_project_ship_path(@project)
      assert_response :success
      assert_select "form.details-form"
      assert_dropdown_off(state)
      assert_select "a[href=?]", new_project_ship_path(@project, retried: 1), text: "Try again" if state == :unavailable
    end

    test "ship page, ship form: #{state} shows the dropdown switched off" do
      linked = make_project(@user, name: "Linked", hackatime: "space-farm")
      (7..9).each { |day| code(@user, D[day], HOUR) }
      hackatime_is(state)
      get new_project_ship_path(linked)
      assert_response :success
      assert_select "form.ship-form"
      # The project already has "space-farm" linked, so its own list shows it (the dropdown is on); when Hackatime could not be asked it says so under it.
      assert_dropdown_on
      assert_select "input[name='hackatime_link[hackatime_projects][]'][value=space-farm][checked]", 1
      assert_select "#hackatime-projects-reason", /isn't connected yet/ if state == :not_connected
      assert_select "#hackatime-projects-reason", /didn't answer just now/ if state == :unavailable
      assert_select "#hackatime-projects-reason a", text: "Try again" if state == :unavailable
      assert_select "#hackatime-projects-reason", 0 if state == :empty
    end
  end

  test "ship form with nothing linked and no ship form shows the details form with the dropdown off" do
    hackatime_is(:empty)
    get new_project_ship_path(@project)
    assert_dropdown_off(:empty)
  end

  # --- a retry that visibly did something, a button that never wraps, and a way back from Settings ---

  test "the first failure says it did not answer; after Try again it says it still is not answering" do
    hackatime_is(:unavailable)
    get new_project_path, headers: FRAME
    assert_select "#hackatime-projects-hint", /didn't answer just now/
    assert_select "#hackatime-projects-hint", { text: /still isn't answering/, count: 0 }
    get new_project_path(retried: 1, project: { name: "Robot Pals" }), headers: FRAME
    assert_select "#hackatime-projects-hint", /Hackatime still isn't answering.*Wait a minute, then try again/m
    assert_select "input#project_name[value='Robot Pals']"
    assert_select "#hackatime-projects-hint a.btn[data-action='click->multi-select#retry']", text: "Try again"
  end

  test "the fix for each reason is a button on its own line, not a link inside the sentence" do
    hackatime_is(:unavailable)
    get new_project_path
    assert_select "#hackatime-projects-hint .multi__action > a.btn", text: "Try again"
    stop_fake_hackatime
    get link_project_path(@project)
    assert_select "#hackatime-projects-hint .multi__action > a.btn[data-action='click->multi-select#carryName']", text: "Connect Hackatime in Settings"
  end

  test "the empty box and its hint do not say the same thing twice" do
    hackatime_is(:empty)
    get new_project_path
    assert_select "summary.multi__summary", "Nothing to choose yet"
    assert_select "#hackatime-projects-hint", /\ANo Hackatime projects to pick yet\./
  end

  test "Settings, reached from the add-a-project form, offers the way back with the typed name, also after the connect trip" do
    get settings_path(back: "new", project: { name: "Robot Pals" }, anchor: "hackatime")
    back_path = new_project_path(project: { name: "Robot Pals" }, return_to: "dashboard")
    assert_select "#hackatime a.btn[href=?]", back_path, text: "Back to adding your project"
    get settings_path # the connect trip comes back without the parameters
    assert_select "#hackatime a.btn[href=?]", back_path, text: "Back to adding your project"
    get back_path
    assert_select "input#project_name[value='Robot Pals']"
  end

  test "Settings, reached from the link form, goes back to that project's link form, and the button goes once Hackatime is connected" do
    get settings_path(back: "link", project_id: @project.id, project: { name: "Space Farm 2" })
    assert_select "#hackatime a.btn[href=?]", link_project_path(@project, project: { name: "Space Farm 2" }), text: "Back to linking your project"
    connect_hackatime(@user)
    get settings_path
    assert_select "#hackatime a.btn", text: "Back to linking your project"
    get settings_path
    assert_select "#hackatime a.btn", { text: /Back to/, count: 0 }
  end

  test "Settings offers no way back for someone else's project, a made-up target, or with no back parameter" do
    other = make_project(users(:new_user), name: "Not Mine", hackatime: nil)
    get settings_path(back: "link", project_id: other.id)
    assert_select "#hackatime a.btn", { text: /Back to/, count: 0 }
    get settings_path(back: "https://evil.example")
    assert_select "#hackatime a.btn", { text: /Back to/, count: 0 }
    get settings_path
    assert_select "#hackatime a.btn", { text: /Back to/, count: 0 }
  end

  # --- the edit page with links already made ---

  test "edit page: with projects linked and Hackatime not answering, the linked ones stay in the dropdown with the reason under it" do
    linked = make_project(@user, name: "Linked", hackatime: "space-farm")
    hackatime_is(:unavailable)
    get edit_project_path(linked)
    assert_dropdown_on
    assert_select "input[name='hackatime_link[hackatime_projects][]'][value=space-farm][checked]", 1
    assert_select "#hackatime-projects-reason", /didn't answer just now.*Only the projects already linked are shown/m
    assert_select "#hackatime-projects-reason a[href=?]", edit_project_path(linked, retried: 1), text: "Try again"
  end

  test "edit page: connected with projects, the dropdown is on" do
    hackatime_is(:ready, names: [ "alpha", "beta" ])
    get edit_project_path(@project)
    assert_dropdown_on
    assert_select "#hackatime-projects-reason", 0
  end

  test "connected, but every Hackatime project is already linked elsewhere: the same switched-off empty state" do
    make_project(@user, name: "Other", hackatime: "alpha")
    hackatime_is(:ready, names: [ "alpha" ])
    get new_project_path
    assert_dropdown_off(:empty)
  end

  test "a connection that needs reconnecting counts as not connected" do
    connect_hackatime(@user, needs_reconnect: true)
    get new_project_path
    assert_dropdown_off(:not_connected)
  end

  # --- the server still takes the old typed param ---

  test "an old form's typed hackatime_link[hackatime_project] still links on create, edit save and ship details" do
    post projects_path, params: { project: { name: "Old Form" }, hackatime_link: { hackatime_project: "old-typed" } }
    assert_equal [ "old-typed" ], @user.projects.find_by!(name: "Old Form").hackatime_project_names

    patch project_path(@project), params: { project: { name: "Space Farm", kind: "game" }, hackatime_link: { hackatime_project: "old-edit" } }
    assert_equal [ "old-edit" ], @project.reload.hackatime_project_names

    other = make_project(@user, name: "Third", hackatime: nil)
    post project_ships_path(other), params: { ship_action: "details", project: { name: "Third", kind: "game" }, hackatime_link: { hackatime_project: "old-ship" } }
    assert_equal [ "old-ship" ], other.reload.hackatime_project_names

    fourth = make_project(@user, name: "Fourth", hackatime: nil)
    post project_hackatime_links_path(fourth), params: { hackatime_link: { hackatime_project: "old-link" } }
    assert_equal [ "old-link" ], fourth.reload.hackatime_project_names
  end

  test "no copy tells anyone to type a Hackatime project name" do
    post project_hackatime_links_path(@project), params: { hackatime_link: { hackatime_project: "" } }
    follow_redirect!
    assert_select ".flash--alert", "Pick a Hackatime project from the list."
  end
end
