require "test_helper"

# PATCH /projects/active: the radio group of overview version b. It does what ProjectsController#activate does.
class ActiveProjectsTest < ActionDispatch::IntegrationTest
  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @first = Project.create!(user: @user, name: "Space Farm", kind: "game")
    @second = Project.create!(user: @user, name: "Pixel Dungeon", kind: "game")
    @theirs = Project.create!(user: users(:new_user), name: "Secret Plans", kind: "tool")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  test "the route is not read as a project id" do
    assert_equal "/projects/active", active_projects_path
    assert_recognizes({ controller: "active_projects", action: "update" }, { path: "/projects/active", method: :patch })
  end

  test "signed-out visitors are sent home" do
    patch active_projects_path, params: { project_id: @second.id }
    assert_redirected_to root_path
    assert @first.reload.active?
  end

  test "choosing a project makes it the only active one and says so" do
    sign_in_as @user
    assert @first.reload.active?
    patch active_projects_path, params: { project_id: @second.id }
    assert_redirected_to projects_path
    assert_equal "Pixel Dungeon is now your active project.", flash[:notice]
    assert @second.reload.active?
    assert_not @first.reload.active?
  end

  test "it records the choice, so the automatic switch holds off, as the card button does" do
    sign_in_as @user
    assert_nil @user.reload.active_project_chosen_at
    patch active_projects_path, params: { project_id: @second.id }
    assert_not_nil @user.reload.active_project_chosen_at
    assert @user.active_choice_unsynced
  end

  test "an archived project cannot be chosen, and says why" do
    sign_in_as @user
    @second.archive!
    patch active_projects_path, params: { project_id: @second.id }
    assert_redirected_to projects_path
    assert_equal "Unarchive Pixel Dungeon first to make it active.", flash[:alert]
    assert @first.reload.active?
  end

  test "someone else's project, or none, is a plain 404" do
    sign_in_as @user
    patch active_projects_path, params: { project_id: @theirs.id }
    assert_response :not_found
    patch active_projects_path
    assert_response :not_found
    assert @first.reload.active?
  end
end
