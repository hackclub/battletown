require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# The dashboard's commit pop-up in its three steps (1 Connect GitHub, 2 Pick your repo, 3 Commit) and the Save button of step 2 (CommitsController#repo).
# Github::Commits and Github::Api are stubbed: nothing here touches the network.
class CommitPopupTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include HackatimeHelper

  REPOS = [ { "full_name" => "octo/newest" }, { "full_name" => "octo/older" } ].freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30, pace_minutes: 60)
    @github_client_id = Rails.configuration.x.github.client_id
    Rails.configuration.x.github.client_id = "test-client"
    @project = make_project(@user)
    connect_hackatime(@user)
    HourEntry.create!(user: @user, local_date: @today - 1, seconds: 1800, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8), recorded_at: 2.days.ago)
    HourEntry.create!(user: @user, local_date: @today, seconds: 3600, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8), recorded_at: 1.hour.ago)
  end

  teardown do
    Rails.configuration.x.github.client_id = @github_client_id
    stop_fake_hackatime
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def connect_github
    GithubConnection.create!(user: @user, github_uid: "5150", login: "octo", access_token: "gho_secret", scopes: "read:user", connected_at: Time.current)
  end

  # Runs the block with GitHub's repository list answering `rows` (status 200) and the commit check answering `status`.
  def with_github(rows: REPOS, code: 200, status: :no_repo, commits: [])
    result = Github::Result.new(status: status, commits: commits, repo: status == :no_repo ? nil : "octo/cat")
    stub_method(Github::Commits, :since, ->(**) { result }) do
      stub_method(Github::Commits, :today, ->(**) { result }) do
        stub_method(Github::Api, :get, ->(*, **) { [ code, JSON.generate(rows) ] }) { yield }
      end
    end
  end

  def popup
    sign_in_as @user
    get dashboard_path(commit: 1)
    assert_response :success
  end

  def current_step = css_select("dialog#commit-dialog .commit-steps__step--current .commit-steps__label").map { |node| node.text.strip }

  test "not connected: step 1, Connect GitHub, with Skip" do
    with_github(status: :no_connection) { popup }
    assert_equal [ "Connect GitHub" ], current_step
    assert_select "dialog#commit-dialog .commit-steps__step", 3
    assert_select "dialog#commit-dialog .commit-steps__step--done", 0
    assert_select "dialog#commit-dialog form[action='/auth/github'] button.btn.btn--primary", "Connect GitHub"
    assert_select "dialog#commit-dialog form[action='#{skip_commit_path}']"
    assert_select "dialog#commit-dialog select", 0
  end

  test "connected, no repository: step 2 lists the player's repositories newest first, with Save, the public-only line and Skip" do
    connect_github
    with_github { popup }
    assert_equal [ "Pick your repo" ], current_step
    assert_select "dialog#commit-dialog .commit-steps__step--done", 1
    assert_select "dialog#commit-dialog form[action='#{commit_repo_path}'] select[name=repo] option[value]", 3 do |options|
      assert_equal [ "", "octo/newest", "octo/older" ], options.map { |option| option["value"] }
    end
    assert_select "dialog#commit-dialog form[action='#{commit_repo_path}'] button.btn.btn--primary", "Save"
    assert_select "dialog#commit-dialog", /Only public repositories show here\./
    assert_select "dialog#commit-dialog form[action='#{skip_commit_path}']"
    assert_select "dialog#commit-dialog a[href*='/edit']", 0
  end

  test "it asks GitHub for the newest pushed repositories with the player's token" do
    connect_github
    seen = nil
    result = Github::Result.new(status: :no_repo, commits: [], repo: nil)
    stub_method(Github::Commits, :today, ->(**) { result }) do
      stub_method(Github::Commits, :since, ->(**) { result }) do
        stub_method(Github::Api, :get, ->(path, **options) { seen = [ path, options ]; [ 200, JSON.generate(REPOS) ] }) { popup }
      end
    end
    assert_equal "/user/repos?per_page=100&sort=pushed", seen.first
    assert_equal "gho_secret", seen.last[:token]
  end

  test "an empty list or a GitHub error says so briefly and still offers Skip" do
    connect_github
    with_github(rows: []) { popup }
    assert_equal [ "Pick your repo" ], current_step
    assert_select "dialog#commit-dialog select", 0
    assert_select "dialog#commit-dialog", /didn't find a public repository/
    assert_select "dialog#commit-dialog form[action='#{skip_commit_path}']"
    with_github(code: 500, rows: {}) { get dashboard_path(commit: 1) }
    assert_select "dialog#commit-dialog select", 0
    assert_select "dialog#commit-dialog", /couldn't reach GitHub/
    assert_select "dialog#commit-dialog form[action='#{skip_commit_path}']"
  end

  test "with a repository: step 3, Check again and Skip" do
    connect_github
    @project.update!(repo_url: "https://github.com/octo/cat")
    with_github(status: :ok) { popup }
    assert_equal [ "Commit" ], current_step
    assert_select "dialog#commit-dialog .commit-steps__step--done", 2
    assert_select "dialog#commit-dialog form[action='#{check_commits_path}'] button.btn.btn--primary", "Check again"
    assert_select "dialog#commit-dialog form[action='#{skip_commit_path}']"
  end

  test "every state's main button is the same plain primary button in the same wrapper" do
    connect_github
    states = { no_connection: "Connect GitHub", no_repo: "Save", ok: "Check again" }
    states.each do |status, label|
      with_github(status: status) { popup }
      assert_select "dialog#commit-dialog .boosts__actions button.btn.btn--primary:not(.btn--lg):not(.btn--sm)", label
    end
  end

  test "saving a listed repository sets the active project's GitHub link and returns to the open pop-up" do
    connect_github
    with_github do
      sign_in_as @user
      post commit_repo_path, params: { repo: "octo/newest" }
    end
    assert_redirected_to dashboard_path(commit: 1)
    assert_equal "https://github.com/octo/newest", @project.reload.repo_url
  end

  test "a repository that is not in the player's list is refused" do
    connect_github
    with_github do
      sign_in_as @user
      post commit_repo_path, params: { repo: "someone/else" }
    end
    assert_redirected_to dashboard_path(commit: 1)
    assert_nil @project.reload.repo_url
    assert_equal "Pick one of the repositories in the list.", flash[:alert]
  end

  test "a name that is not a repository at all, or a blank one, is refused" do
    connect_github
    with_github(rows: [ { "full_name" => "octo/ok" }, { "full_name" => "bad name/with space" } ]) do
      sign_in_as @user
      post commit_repo_path, params: { repo: "bad name/with space" }
      assert_nil @project.reload.repo_url
      post commit_repo_path, params: { repo: "" }
      assert_nil @project.reload.repo_url
    end
  end

  test "saving needs a GitHub connection" do
    with_github do
      sign_in_as @user
      post commit_repo_path, params: { repo: "octo/newest" }
    end
    assert_nil @project.reload.repo_url
  end

  test "saving needs a signed-in player" do
    post commit_repo_path, params: { repo: "octo/newest" }
    assert_redirected_to root_path
  end

  test "development's fake GitHub lists a few repositories" do
    assert_operator Github::DevFake.repos.size, :>=, 3
    assert Github::DevFake.repos.all? { |name| Projects::RepoUrl.normalize("https://github.com/#{name}") }
  end
end
