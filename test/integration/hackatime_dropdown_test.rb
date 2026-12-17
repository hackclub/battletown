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
    not_connected: { summary: "Connect Hackatime to choose projects", hint: /isn't connected yet, so we can't list your projects/, action: "Connect Hackatime on your dashboard" },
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
    test "link page with no project (the dashboard's button): #{state} shows the dropdown switched off" do
      hackatime_is(state)
      get link_projects_path, headers: FRAME
      assert_response :success
      assert_dropdown_off(state)
      assert_select "input[required]", 0
      assert_select "a.btn[href=?]", link_projects_path(retried: 1), text: "Try again" if state == :unavailable
      assert_select "a.btn[href=?][data-turbo-frame=_top]", dashboard_path if state == :not_connected
      get link_projects_path, headers: FRAME
      assert_dropdown_off(state)
    end

    test "link page: #{state} shows the dropdown switched off with a clear message, and the button waits" do
      hackatime_is(state)
      get link_project_path(@project), headers: FRAME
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
      assert_select ".alert[data-variant=destructive]", /Add at least one Hackatime project/
      assert_dropdown_off(state)
      assert_equal 0, @project.hackatime_links.count
    end

    test "edit page, Hackatime row: #{state} shows the dropdown switched off, and saving another row still works" do
      hackatime_is(state)
      get edit_project_field_path(@project, "hackatime"), headers: { "Turbo-Frame" => "field_hackatime" }
      assert_response :success
      assert_dropdown_off(state)
      assert_select "a[href=?]", edit_project_field_path(@project, "hackatime", retried: 1), text: "Try again" if state == :unavailable
      patch project_field_path(@project, "name"), params: { project: { name: "Space Farm 2" } }
      assert_redirected_to edit_project_path(@project)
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
      assert_select "#ship-item-coding input[name='hackatime_link[hackatime_projects][]'][value=space-farm][checked]", 1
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

  # --- a retry that visibly did something, a button that never wraps ---

  test "the first failure says it did not answer; after Try again it says it still is not answering" do
    hackatime_is(:unavailable)
    get link_projects_path, headers: FRAME
    assert_select "#hackatime-projects-hint", /didn't answer just now/
    assert_select "#hackatime-projects-hint", { text: /still isn't answering/, count: 0 }
    get link_projects_path(retried: 1), headers: FRAME
    assert_select "#hackatime-projects-hint", /Hackatime still isn't answering.*Wait a minute, then try again/m
    assert_select "#hackatime-projects-hint a.btn[data-action='click->multi-select#retry']", text: "Try again"
  end

  test "the fix for each reason is a button on its own line, not a link inside the sentence" do
    fake = hackatime_is(:unavailable)
    get link_projects_path, headers: FRAME
    assert_select "#hackatime-projects-hint .multi__action > a.btn", text: "Try again"
    # Hackatime now turns the token away: the picture is "not connected". (This used to stop the fake, which sent the request to the real
    # Hackatime host and passed or failed with whatever that answered: on GitHub's runners it no longer answers with a rejection.)
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 403, {} ] }
    get link_project_path(@project), headers: FRAME
    assert_select "#hackatime-projects-hint .multi__action > a.btn", text: "Connect Hackatime on your dashboard"
  end

  test "the empty box and its hint do not say the same thing twice" do
    hackatime_is(:empty)
    get link_projects_path, headers: FRAME
    assert_select "summary.multi__summary", "Nothing to choose yet"
    assert_select "#hackatime-projects-hint", /\ANo Hackatime projects to pick yet\./
  end

  test "not connected: the button leads to the dashboard, where Hackatime is connected, and Settings is never named" do
    hackatime_is(:not_connected)
    [ link_projects_path, link_project_path(@project) ].each do |path|
      get path, headers: FRAME
      assert_select "#hackatime-projects-hint a.btn[href=?][data-turbo-frame=_top]", dashboard_path, text: "Connect Hackatime on your dashboard"
      assert_no_match(/Settings/, css_select("#hackatime-projects-hint").text)
    end
  end

  # --- the edit page with links already made ---

  test "edit page: with projects linked and Hackatime not answering, the linked ones stay in the dropdown with the reason under it" do
    linked = make_project(@user, name: "Linked", hackatime: "space-farm")
    hackatime_is(:unavailable)
    get edit_project_field_path(linked, "hackatime"), headers: { "Turbo-Frame" => "field_hackatime" }
    assert_dropdown_on
    assert_select "input[name='hackatime_link[hackatime_projects][]'][value=space-farm][checked]", 1
    assert_select "#hackatime-projects-reason", /didn't answer just now.*Only the projects already linked are shown/m
    assert_select "#hackatime-projects-reason a[href=?]", edit_project_field_path(linked, "hackatime", retried: 1), text: "Try again"
  end

  test "edit page: connected with projects, the dropdown is on" do
    hackatime_is(:ready, names: [ "alpha", "beta" ])
    get edit_project_field_path(@project, "hackatime"), headers: { "Turbo-Frame" => "field_hackatime" }
    assert_dropdown_on
    assert_select "#hackatime-projects-reason", 0
  end

  test "connected, but every Hackatime project is already linked elsewhere: the same switched-off empty state" do
    make_project(@user, name: "Other", hackatime: "alpha")
    hackatime_is(:ready, names: [ "alpha" ])
    get link_projects_path, headers: FRAME
    assert_dropdown_off(:empty)
  end

  test "a connection that needs reconnecting counts as not connected" do
    connect_hackatime(@user, needs_reconnect: true)
    get link_projects_path, headers: FRAME
    assert_dropdown_off(:not_connected)
  end

  # --- the note "One you already linked to another of your projects isn't listed." ---

  NOTE = "One you already linked to another of your projects isn't listed."
  NOTE_PAGES = {
    "link page" => -> { link_projects_path },
    "link page for a project" => -> { link_project_path(@project) },
    "new project page" => -> { new_project_path },
    "ship page details form" => -> { new_project_ship_path(@project) }
  }.freeze

  NOTE_PAGES.each do |label, path|
    test "#{label}: no note for a player with one project and no other links" do
      hackatime_is(:ready, names: [ "alpha", "beta" ])
      get instance_exec(&path), headers: (label.start_with?("link page") ? FRAME : {})
      assert_response :success
      assert_dropdown_on
      assert_select "#hackatime-rules-hint li", text: NOTE, count: 0
    end

    test "#{label}: the note shows when another project holds a Hackatime project the list left out" do
      make_project(@user, name: "Other", hackatime: "alpha")
      hackatime_is(:ready, names: [ "alpha", "beta" ])
      get instance_exec(&path), headers: (label.start_with?("link page") ? FRAME : {})
      assert_response :success
      assert_dropdown_on
      assert_select "#hackatime-rules-hint li", text: NOTE, count: 1
    end

    test "#{label}: no note when the other project's link is not something Hackatime lists" do
      make_project(@user, name: "Other", hackatime: "gone")
      hackatime_is(:ready, names: [ "alpha", "beta" ])
      get instance_exec(&path), headers: (label.start_with?("link page") ? FRAME : {})
      assert_response :success
      assert_select "#hackatime-rules-hint li", text: NOTE, count: 0
    end
  end

  test "edit page row hides the rules, and so the note, even when a name is left out" do
    make_project(@user, name: "Other", hackatime: "alpha")
    hackatime_is(:ready, names: [ "alpha", "beta" ])
    get edit_project_field_path(@project, "hackatime"), headers: { "Turbo-Frame" => "field_hackatime" }
    assert_select "#hackatime-rules-hint", 0
  end

  # --- the server still takes the old typed param ---

  test "an old form's typed hackatime_link[hackatime_project] still links on link and ship details" do
    patch link_projects_path, params: { hackatime_link: { hackatime_project: "old-new" } }
    assert_equal [ "old-new" ], @user.projects.find_by!(name: "old-new").hackatime_project_names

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
    assert_select ".toast[data-category='error']", "Pick a Hackatime project from the list."
  end
end
