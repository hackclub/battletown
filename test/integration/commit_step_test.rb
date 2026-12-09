require "test_helper"

# GitHub linking and the commit pop-up's buttons ("Skip for now", the development fake). The dashboard's own commit step is in DashboardTest, and the
# rules for it in Dashboard::StageTest (Github::Commits is stubbed: nothing here touches the network).
class CommitStepTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:onboarded)
    @user.update_columns(pace_minutes: 120)
  end

  def sign_in(user)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
    OmniAuth.config.test_mode = false
  end

  def mock_github(uid: "5150", login: "octo", token: "gho_secret")
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:github] = OmniAuth::AuthHash.new(provider: "github", uid: uid, info: { nickname: login }, credentials: { "token" => token, "scope" => "read:user" })
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    OmniAuth.config.mock_auth[:github] = nil
  end

  test "the callback links the signed-in player and returns to the dashboard with the pop-up open" do
    sign_in @user
    mock_github
    assert_difference "GithubConnection.count", 1 do
      get "/auth/github/callback"
    end
    assert_redirected_to dashboard_path(commit: 1)
    connection = @user.reload.github_connection
    assert_equal "octo", connection.login
    assert_equal "gho_secret", connection.access_token
    assert_not_equal "gho_secret", connection.access_token_before_type_cast
  end

  test "connecting GitHub, by the callback, ends I don't use GitHub" do
    sign_in @user
    @user.update_columns(github_opt_out_at: Time.current)
    assert @user.reload.github_opted_out?
    mock_github
    get "/auth/github/callback"
    assert_nil @user.reload.github_opt_out_at
    assert_not @user.github_opted_out?
  end

  test "a GitHub account already used by someone else is refused" do
    GithubConnection.create!(user: users(:new_user), github_uid: "5150", login: "octo", access_token: "x", connected_at: Time.current)
    sign_in @user
    mock_github
    assert_no_difference "GithubConnection.count" do
      get "/auth/github/callback"
    end
    assert_nil @user.reload.github_connection
  end

  test "skipping records a skip on the active project while a commit is the next step" do
    sign_in @user
    project = Project.create!(user: @user, name: "Space Farm", kind: "game")
    due = Dashboard::Stage::View.new(headline: "", cta: :commit, cta_label: "", reason: nil, ticks: [], streak_tick: nil)
    stage_result = Struct.new(:stage, :project).new(due, Struct.new(:id).new(project.id))
    stub_method(Dashboard::Presenter, :new, ->(**) { stage_result }) do
      post "/dashboard/commit/skip"
    end
    assert_redirected_to dashboard_path(commit: 1)
    assert_equal [ project.id ], CommitSkip.where(user: @user).pluck(:project_id)
  end

  test "skipping when no commit is due writes nothing" do
    sign_in @user
    post "/dashboard/commit/skip"
    assert_equal 0, CommitSkip.where(user: @user).count
  end

  test "the fake-commit button does not exist outside development" do
    sign_in @user
    post "/dashboard/commit/fake"
    assert_response :not_found
  end

  test "the commit buttons need a signed-in player" do
    post "/dashboard/commit/skip"
    assert_redirected_to root_path
  end
end
