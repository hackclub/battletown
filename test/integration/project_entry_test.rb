require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"

# The way from the dashboard to the projects page, on both dashboards: the band's project name is a plain label, "Projects" is in the gear menu (the dashboard's and
# the Armoury's) and in the footer of every other page; with no active project the band keeps its quiet "All projects" link (app/views/dashboard/project_entries).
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

    test "the band's name is a plain label over the bar, not a menu or a link, on the #{layout} dashboard" do
      make_projects("Space Farm", "Pixel Dungeon")
      dashboard(v2: v2)
      assert_select ".stage__next p.stage__edit.band-name .stage__edit-name", text: "Space Farm"
      assert_select ".stage__next .band-name .stage__edit-note", text: "this ship", count: (v2 ? 1 : 0)
      assert_select ".stage__next .band-name a, .stage__next .band-name button, .stage__next .band-name summary", 0
      assert_select ".project-switch", 0
      assert_select ".stage__next a[href=?]", projects_path, 0, "the band itself has no link to the projects page while a project is active"
    end

    test "the gear menu's Projects item is the way to switch and edit, on the #{layout} dashboard" do
      make_projects("Space Farm", "Pixel Dungeon")
      dashboard(v2: v2)
      assert_select ".account-menu--gear .account-menu__items a[role=menuitem][href=?]", projects_path, text: "Projects"
    end

    test "with no active project there is no label, only the plain All projects link under the band's card, on the #{layout} dashboard" do
      dashboard(v2: v2)
      assert_select ".band-name", 0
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

  test "never shows another player's projects" do
    make_projects("Space Farm")
    Project.create!(user: users(:new_user), name: "Secret Plans", kind: "tool")
    dashboard
    assert_no_match(/Secret Plans/, response.body)
  end

  test "a name with markup is escaped in the band's label" do
    make_projects("<b>Space</b> Farm")
    dashboard
    assert_select ".band-name b", 0
    assert_includes response.body, "&lt;b&gt;Space&lt;/b&gt; Farm"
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
    items = css_select(".stage__gear .account-menu__items .account-menu__item").map { |item| item.text.squish }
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
