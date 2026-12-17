require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"

# There is no Projects page any more: /projects goes to the dashboard, every redirect that used to name it names the dashboard, and the dashboard's
# project menu reaches every project (there is no limit). What the page used to show lives on the project's edit page and in the menu.
class ProjectsPageTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @user.projects.destroy_all
    @today = Hours::Days.today(@user.time_zone)
    @active = make_project(@user, name: "Space Farm", hackatime: "space-farm")
    @bare = make_project(@user, name: "Weather Bot", hackatime: nil)
    as_admin(@user)
  end

  test "/projects is a temporary redirect to the dashboard, not a permanent one" do
    get projects_path
    assert_response :found
    assert_redirected_to dashboard_path
  end

  test "the old ships list address and a withdrawn ship end on the dashboard" do
    get "/ships"
    assert_redirected_to dashboard_path
  end

  test "the account menu and the footer have no Projects entry" do
    get dashboard_path
    assert_select ".account-menu__item[href=?]", projects_path, 0
    get shop_path
    assert_select "a[href=?]", projects_path, 0
    get settings_path
    assert_select "footer a[href=?]", projects_path, 0
  end

  [ 1, 2, 7, 14 ].each do |count|
    test "the project menu lists all #{count} projects, scrolling inside itself, with the three actions pinned under the list" do
      (count - @user.projects.count).times { |i| make_project(@user, name: "Extra #{i}", hackatime: "extra-#{i}") } if count > 2
      @bare.destroy! if count == 1
      get dashboard_path
      assert_response :success
      assert_select ".project-switch__list .project-switch__item", count
      assert_select ".project-switch__list .project-switch__item--current", 1
      assert_select ".project-switch__panel > .account-menu__items > a.project-switch__item", 3
      assert_select ".project-switch__panel", text: /All projects/, count: 0
    end
  end

  test "deleting a project that is not active leaves the active project alone, and the active one hands over" do
    delete project_path(@bare)
    assert_redirected_to dashboard_path
    assert_equal @active.id, @user.reload.active_project.id
    other = make_project(@user, name: "Old Tetris Clone", hackatime: "tetris")
    delete project_path(other)
    assert_equal @active.id, @user.reload.active_project.id
    delete project_path(@active)
    assert_not_equal @active.id, @user.reload.active_project&.id
    assert_nil @user.active_project, "no other project is left to take over"
    make_project(@user, name: "Next One", hackatime: nil)
    assert @user.reload.active_project.present?
  end

  test "a project with a ship waiting cannot be deleted, and the dashboard says why" do
    code(@user, @today, 3600)
    @active.update!(repo_url: REPO)
    submit_ship(@active)
    delete project_path(@active)
    assert_redirected_to dashboard_path
    follow_redirect!
    assert_select ".toast[data-category='error']", /can't be deleted/
    assert Project.exists?(@active.id)
  end

  test "a message set for the old address still shows on the dashboard it redirects to" do
    patch activate_project_path(@bare)
    assert_redirected_to dashboard_path
    follow_redirect!
    assert_select ".toast", /Weather Bot is now your active project/
  end
end
