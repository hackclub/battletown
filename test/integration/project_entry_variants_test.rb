require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"

# The three ways from the dashboard to the projects page (app/views/dashboard/project_entries/_a|_b|_c, ProjectVariants slot :entry), on both dashboards:
# a "Projects" item in the gear menu and the footer, the band's project name as a projects menu, and an "All projects" link beside the name.
class ProjectEntryVariantsTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @user.projects.destroy_all
    @today = Hours::Days.today(@user.time_zone)
  end

  def variant_of_entry = response.body[/<!-- entry variant ([abc]) -->/, 1]

  # The dashboard for an admin who picked version `variant`, in the older (v1) or the redesigned (v2) layout.
  def dashboard(variant, v2: false, **params)
    v2 ? Flipper.enable(:dashboard_v2) : Flipper.disable(:dashboard_v2)
    as_admin(@user)
    get dashboard_path(entry: variant, **params)
    assert_response :success
  end

  def make_projects(*names)
    names.map { |name| make_project(@user, name: name, hackatime: name.parameterize) }
  end

  [ false, true ].each do |v2|
    layout = v2 ? "redesigned" : "older"

    test "a: the gear menu has Projects first, nothing else on the #{layout} dashboard changes, and the band's name is still the plain edit link" do
      farm, = make_projects("Space Farm", "Pixel Dungeon")
      dashboard("a", v2: v2)
      assert_equal "a", variant_of_entry
      assert_select ".account-menu__items .account-menu__item:first-child[href=?]", projects_path, text: "Projects"
      assert_select ".account-menu__items .account-menu__item[role=menuitem][href=?]", projects_path, 1
      assert_select "a.stage__edit[href=?]", edit_project_path(farm, from: "dashboard")
      assert_select ".project-switch", 0
      assert_select ".project-line", 0
    end

    test "a: a player with no project still gets it (the projects page is where one is made) on the #{layout} dashboard" do
      dashboard("a", v2: v2)
      assert_select ".account-menu__item[href=?]", projects_path, text: "Projects"
    end

    test "b: the band's name is a menu button with the projects, the active one checked, on the #{layout} dashboard" do
      farm, dungeon = make_projects("Space Farm", "Pixel Dungeon")
      dashboard("b", v2: v2)
      assert_equal "b", variant_of_entry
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
      assert_select ".project-line", 0
      assert_select ".account-menu__item[href=?]", projects_path, text: "Projects", count: 0
    end

    test "b: with one project the menu still opens, holding Edit and All projects, on the #{layout} dashboard" do
      farm, = make_projects("Space Farm")
      dashboard("b", v2: v2)
      assert_select ".project-switch .project-switch__item--current", 1
      assert_select ".project-switch form", 0
      assert_select ".project-switch a[href=?]", edit_project_path(farm, from: "dashboard")
      assert_select ".project-switch a[href=?]", projects_path
    end

    test "b: with no active project there is no menu, only the plain All projects link under the band's card, on the #{layout} dashboard" do
      dashboard("b", v2: v2)
      assert_select ".project-switch", 0
      assert_select ".stage__next .project-none a.project-line__all[href=?]", projects_path, text: /All projects/
      assert_select ".project-line__count", 0
    end

    test "b: no active project but two projects shows the count, on the #{layout} dashboard" do
      make_projects("Space Farm", "Pixel Dungeon").each { |project| project.update_columns(active: false) }
      dashboard("b", v2: v2)
      assert_select ".project-none a.project-line__all .project-line__count", text: "2"
    end

    test "a: with no active project nothing is added to the band, on the #{layout} dashboard" do
      dashboard("a", v2: v2)
      assert_select ".project-none", 0
    end

    test "c: the name stays the edit link and All projects with the count sits beside it, on the #{layout} dashboard" do
      farm, = make_projects("Space Farm", "Pixel Dungeon", "Weather Bot")
      dashboard("c", v2: v2)
      assert_equal "c", variant_of_entry
      assert_select ".project-line" do
        assert_select "a.stage__edit[href=?]", edit_project_path(farm, from: "dashboard")
        assert_select "a.project-line__all[href=?]", projects_path, text: /All projects\s*3/ do
          assert_select ".project-line__count", text: "3"
        end
      end
      assert_select ".project-switch", 0
      assert_select "a.stage__edit span[data-icon-box] svg.next-step__arrow"
    end

    test "c: one project shows no count on the #{layout} dashboard" do
      make_projects("Space Farm")
      dashboard("c", v2: v2)
      assert_select "a.project-line__all[href=?]", projects_path, text: "All projects"
      assert_select ".project-line__count", 0
    end

    test "c: with no active project the line is gone and the plain All projects link stands under the card, on the #{layout} dashboard" do
      dashboard("c", v2: v2)
      assert_select ".project-line", 0
      assert_select ".stage__next .project-none a.project-line__all[href=?]", projects_path, text: /All projects/
    end

    test "every dashboard renders the projects pop-up once, and a frame response carries none, on the #{layout} dashboard" do
      make_projects("Space Farm")
      %w[a b c].each do |variant|
        dashboard(variant, v2: v2)
        assert_select "dialog turbo-frame#new_project", 1, "version #{variant}"
      end
      get dashboard_path, headers: { "Turbo-Frame" => "stage" }
      assert_response :success
      assert_select "dialog", 0
      assert_select "turbo-frame#new_project", 0
    end
  end

  test "players without the override get version a, whatever the address says, on both dashboards" do
    make_projects("Space Farm", "Pixel Dungeon")
    [ false, true ].each do |v2|
      v2 ? Flipper.enable(:dashboard_v2) : Flipper.disable(:dashboard_v2)
      sign_in_as @user
      get dashboard_path(entry: "b")
      assert_equal "a", variant_of_entry
      assert_select ".project-switch", 0
      assert_select ".project-line", 0
      assert_select ".account-menu__item[href=?]", projects_path, text: "Projects"
    end
  end

  test "exactly one version renders: each leaves the markers of the other two out" do
    make_projects("Space Farm", "Pixel Dungeon")
    markers = { "a" => ".account-menu--gear:not(.project-switch) .account-menu__item[href='/projects']", "b" => ".project-switch", "c" => ".project-line" }
    markers.each_key do |shown|
      dashboard(shown)
      markers.each { |variant, selector| assert_select selector, (variant == shown ? 1 : 0), "version #{shown} shows #{variant}'s marker?" }
    end
  end

  test "b: lists live projects only, active first then the oldest, leaves out a closed one and an archived one, and shows at most six" do
    names = %w[Alpha Bravo Charlie Delta Echo Foxtrot Golf Hotel]
    projects = make_projects(*names)
    closed = projects[1]
    code(@user, @today - 3, 600, hackatime: closed.hackatime_links.first.hackatime_project)
    submit_ship(closed).update_columns(status: "rejected", reviewed_at: Time.current, rejection_reason: "no")
    projects[2].archive!
    projects[3].make_active!
    dashboard("b")
    listed = css_select(".project-switch [role=menu] .project-switch__name").first(6).map { |node| node.text.squish }
    assert_equal %w[Delta Alpha Echo Foxtrot Golf Hotel].first(6), listed.first(6)
    assert_select ".project-switch .project-switch__item--current", text: /Delta/
    assert_select ".project-switch .project-switch__name", text: "Bravo", count: 0
    assert_select ".project-switch .project-switch__name", text: "Charlie", count: 0
    assert_select ".project-switch form", 5
    assert_select ".project-switch a[href=?]", projects_path, text: "All projects"
  end

  test "b: never lists another player's projects" do
    make_projects("Space Farm")
    Project.create!(user: users(:new_user), name: "Secret Plans", kind: "tool")
    dashboard("b")
    assert_select ".project-switch", text: /Secret Plans/, count: 0
  end

  test "b: a name with markup is escaped, and a long name is written in full" do
    long = "The Extraordinarily Long Named Project That Goes On And On O"
    farm, = make_projects("<b>Space</b> Farm", long)
    dashboard("b")
    assert_select ".project-switch b", 0
    assert_includes response.body, "&lt;b&gt;Space&lt;/b&gt; Farm"
    assert_select ".project-switch__name", text: long
  end

  test "b: choosing another project makes it the active one and comes back to the dashboard with the notice" do
    farm, dungeon = make_projects("Space Farm", "Pixel Dungeon")
    dashboard("b")
    patch activate_project_path(dungeon, return_to: "dashboard")
    assert_redirected_to dashboard_path
    follow_redirect!
    assert_match "Pixel Dungeon is now your active project", response.body
    assert dungeon.reload.active?
    assert_not farm.reload.active?
  end

  test "b and c add at most two queries to a dashboard render, and a adds none" do
    make_projects("Space Farm", "Pixel Dungeon", "Weather Bot")
    queries = lambda do |variant|
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { dashboard(variant) }
      count
    end
    queries.call("a") # warm up (flags, caches)
    base = queries.call("a")
    assert_operator queries.call("b"), :<=, base + 2
    assert_operator queries.call("c"), :<=, base + 1
  end

  test "the footer carries Projects after Dashboard on other pages, in every version" do
    as_admin(@user)
    get settings_path(entry: "a")
    assert_select "nav[aria-label='Your account'] a[href=?]", projects_path, text: "Projects"
    links = css_select("nav[aria-label='Your account'] a").map { |link| link.text.squish }
    assert_equal "Dashboard", links.first
    assert_equal "Projects", links.second
    %w[b c].each do |letter|
      get settings_path(entry: letter)
      assert_select "nav[aria-label='Your account'] a[href=?]", projects_path, text: "Projects"
    end
  end

  test "the Armoury's gear menu has Dashboard and then Projects, in every version" do
    as_admin(@user)
    %w[a b c].each do |letter|
      get shop_path(entry: letter)
      assert_response :success
      items = css_select(".account-menu__items .account-menu__item").map { |item| item.text.squish }
      assert_equal %w[Dashboard Projects], items.first(2), "version #{letter}"
    end
  end

  test "on the dashboard the gear lists Projects in version a only (b and c carry the entry on the band)" do
    @user.projects.destroy_all
    %w[a b c].each do |letter|
      dashboard(letter)
      items = css_select(".stage__gear .account-menu__items .account-menu__item").map { |item| item.text.squish }
      assert_equal(letter == "a", items.include?("Projects"), "version #{letter}")
    end
  end

  test "someone still onboarding gets no Projects link in the footer" do
    new_user = users(:new_user)
    as_admin(new_user)
    get root_path(entry: "a")
    assert_select "nav[aria-label='Your account'] a[href=?]", projects_path, 0
  end
end
