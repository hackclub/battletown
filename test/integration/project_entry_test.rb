require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"

# The way from the dashboard to the projects page (app/views/dashboard/project_entries), on both dashboards: the band's project name is a projects menu,
# "Projects" is in the Armoury's gear menu and in the footer of every other page.
class ProjectEntryTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @user.projects.destroy_all
    @today = Hours::Days.today(@user.time_zone)
  end

  # The dashboard, in the older (v1) or the redesigned (v2) layout.
  def dashboard(v2: false, **params)
    v2 ? Flipper.enable(:dashboard_v2) : Flipper.disable(:dashboard_v2)
    as_admin(@user)
    get dashboard_path(**params)
    assert_response :success
  end

  def make_projects(*names)
    names.map { |name| make_project(@user, name: name, hackatime: name.parameterize) }
  end

  [ false, true ].each do |v2|
    layout = v2 ? "redesigned" : "older"

    test "the band's name is a menu button with the projects, the active one checked, on the #{layout} dashboard" do
      farm, dungeon = make_projects("Space Farm", "Pixel Dungeon")
      dashboard(v2: v2)
      assert_select "details.project-switch.account-menu--up[data-controller~=account-menu]" do
        assert_select "summary.stage__edit[aria-haspopup=menu][data-account-menu-target=button]", text: /Space Farm/
        assert_select "summary .project-switch__chevron[data-icon-box] svg"
        assert_select "summary .stage__edit-note", text: "this ship", count: (v2 ? 1 : 0)
        assert_select ".account-menu__who", text: /Your projects/
        assert_select "[role=menu] .project-switch__item--current[role=menuitemradio][aria-checked=true]", text: /Space Farm/ do
          assert_select ".project-switch__check svg"
        end
        assert_select "form[action=?][method=post] input[name=_method][value=patch]", activate_project_path(dungeon, return_to: "dashboard")
        assert_select "form button[role=menuitemradio][aria-checked=false]", text: "Pixel Dungeon"
        assert_select "a[role=menuitem][href=?]", edit_project_path(farm, from: "dashboard"), text: "Edit this project"
        assert_select "a[role=menuitem][href=?]", projects_path, text: "All projects"
      end
      assert_select "a.stage__edit", 0, "the plain edit link is gone: the menu holds it"
      assert_select ".account-menu--gear .account-menu__item[href=?]", projects_path, text: "Projects", count: 1, message: "the gear menu keeps its Projects item too"
    end

    test "with one project the menu still opens, holding Edit and All projects, on the #{layout} dashboard" do
      farm, = make_projects("Space Farm")
      dashboard(v2: v2)
      assert_select ".project-switch .project-switch__item--current", 1
      assert_select ".project-switch form", 0
      assert_select ".project-switch a[href=?]", edit_project_path(farm, from: "dashboard")
      assert_select ".project-switch a[href=?]", projects_path
    end

    test "with no active project there is no menu, only the plain All projects link under the band's card, on the #{layout} dashboard" do
      dashboard(v2: v2)
      assert_select ".project-switch", 0
      assert_select ".stage__next .project-none a.project-all[href=?]", projects_path, text: /All projects/
      assert_select ".project-all__count", 0
    end

    test "no active project but two projects shows the count, on the #{layout} dashboard" do
      make_projects("Space Farm", "Pixel Dungeon").each { |project| project.update_columns(active: false) }
      dashboard(v2: v2)
      assert_select ".project-none a.project-all .project-all__count", text: "2"
    end

    test "the dashboard renders the projects pop-up once, and a frame response carries none, on the #{layout} dashboard" do
      make_projects("Space Farm")
      dashboard(v2: v2)
      assert_select "dialog turbo-frame#new_project", 1
      get dashboard_path, headers: { "Turbo-Frame" => "stage" }
      assert_response :success
      assert_select "dialog", 0
      assert_select "turbo-frame#new_project", 0
    end
  end

  test "the old entry switch does nothing: no parameter, no bar, no cookie" do
    make_projects("Space Farm", "Pixel Dungeon")
    dashboard(entry: "a")
    assert_select ".project-switch", 1
    assert_select ".project-line", 0
    assert_no_match(/Versions/, response.body)
    assert_nil cookies[:project_variant_entry]
  end

  test "lists every project, active first then the oldest, leaves out a closed one, and shows at most six" do
    names = %w[Alpha Bravo Charlie Delta Echo Foxtrot Golf Hotel]
    projects = make_projects(*names)
    closed = projects[1]
    code(@user, @today - 3, 600, hackatime: closed.hackatime_links.first.hackatime_project)
    submit_ship(closed).update_columns(status: "rejected", reviewed_at: Time.current, rejection_reason: "no")
    projects[3].make_active!
    dashboard
    listed = css_select(".project-switch [role=menu] .project-switch__name").first(6).map { |node| node.text.squish }
    assert_equal %w[Delta Alpha Charlie Echo Foxtrot Golf], listed
    assert_select ".project-switch .project-switch__item--current", text: /Delta/
    assert_select ".project-switch .project-switch__name", text: "Bravo", count: 0
    assert_select ".project-switch form", 5
    assert_select ".project-switch a[href=?]", projects_path, text: "All projects (7)"
  end

  test "never lists another player's projects" do
    make_projects("Space Farm")
    Project.create!(user: users(:new_user), name: "Secret Plans", kind: "tool")
    dashboard
    assert_select ".project-switch", text: /Secret Plans/, count: 0
  end

  test "a name with markup is escaped, and a long name is written in full" do
    long = "The Extraordinarily Long Named Project That Goes On And On O"
    make_projects("<b>Space</b> Farm", long)
    dashboard
    assert_select ".project-switch b", 0
    assert_includes response.body, "&lt;b&gt;Space&lt;/b&gt; Farm"
    assert_select ".project-switch__name", text: long
  end

  test "choosing another project makes it the active one and comes back to the dashboard with the notice" do
    farm, dungeon = make_projects("Space Farm", "Pixel Dungeon")
    dashboard
    patch activate_project_path(dungeon, return_to: "dashboard")
    assert_redirected_to dashboard_path
    follow_redirect!
    assert_match "Pixel Dungeon is now your active project", response.body
    assert dungeon.reload.active?
    assert_not farm.reload.active?
  end

  test "the menu costs the same number of queries for one project as for several" do
    queries = lambda do
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { dashboard }
      count
    end
    make_projects("Space Farm")
    queries.call # warm up (flags, caches)
    one = queries.call
    make_projects("Pixel Dungeon", "Weather Bot", "Golf Cart")
    queries.call
    assert_operator queries.call, :<=, one + 1
  end

  test "the footer carries Projects after Dashboard on other pages" do
    as_admin(@user)
    get settings_path
    assert_select "nav[aria-label='Your account'] a[href=?]", projects_path, text: "Projects"
    links = css_select("nav[aria-label='Your account'] a").map { |link| link.text.squish }
    assert_equal "Dashboard", links.first
    assert_equal "Projects", links.second
  end

  test "the Armoury's gear menu has Dashboard and then Projects" do
    as_admin(@user)
    get shop_path
    assert_response :success
    items = css_select(".account-menu__items .account-menu__item").map { |item| item.text.squish }
    assert_equal %w[Dashboard Projects], items.first(2)
  end

  test "on the dashboard the gear lists Projects, then Settings" do
    make_projects("Space Farm")
    dashboard
    items = css_select(".account-menu--gear .account-menu__items [role=menuitem]").map { |node| node.text.squish }
    assert_equal %w[Projects Settings], items.first(2)
  end

  test "the gear's Join Hack Club's Slack item shows only while Slack is not linked, on both dashboards" do
    [ false, true ].each do |v2|
      @user.update!(slack_id: nil)
      dashboard(v2: v2)
      assert_select ".account-menu--gear .account-menu__items a[role=menuitem][href='https://slack.hackclub.com'][target=_blank]", text: "Join Hack Club's Slack"
      assert_select ".stage__next a[href='https://slack.hackclub.com'], .stage__toast", 0, "the band no longer carries a Slack card"
      @user.update!(slack_id: "U123TEST")
      get dashboard_path
      assert_select ".account-menu__item[href='https://slack.hackclub.com']", 0
    end
  end

  test "someone still onboarding gets no Projects link in the footer" do
    new_user = users(:new_user)
    as_admin(new_user)
    get root_path
    assert_select "nav[aria-label='Your account'] a[href=?]", projects_path, 0
  end
end
