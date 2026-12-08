require "test_helper"

# The dashboard's commit step and pop-up, GitHub linking and "Skip for now" (Github::Commits is stubbed: nothing here touches the network).
class CommitMarksTest < ActionDispatch::IntegrationTest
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

  test "a GitHub account already used by someone else is refused" do
    GithubConnection.create!(user: users(:new_user), github_uid: "5150", login: "octo", access_token: "x", connected_at: Time.current)
    sign_in @user
    mock_github
    assert_no_difference "GithubConnection.count" do
      get "/auth/github/callback"
    end
    assert_nil @user.reload.github_connection
  end

  test "skipping records the due mark for today and is idempotent" do
    sign_in @user
    due = Dashboard::Stage::View.new(phase: :ship, headline: "", cta: :commit, cta_label: "", reason: nil, ticks: [], streak_tick: nil, commit_mark: 1)
    stage_result = Struct.new(:stage, :today_date).new(due, Date.new(2026, 11, 14))
    stub_method(Dashboard::Presenter, :new, ->(**) { stage_result }) do
      2.times { post "/dashboard/commit/skip" }
    end
    assert_redirected_to dashboard_path(commit: 1)
    assert_equal [ [ 1, Date.new(2026, 11, 14) ] ], CommitSkip.where(user: @user).pluck(:mark, :day)
  end

  test "skipping when no mark is due writes nothing" do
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
