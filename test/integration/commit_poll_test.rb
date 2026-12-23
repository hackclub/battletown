require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# The dashboard's background GitHub check (CommitsController#poll, the commit-watch controller): a fresh check, at most one GitHub call per player
# per 55 seconds, and the controller attached only while GitHub is being asked for a due commit. Github::Commits is stubbed: nothing touches the network.
class CommitPollTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include HackatimeHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30, pace_minutes: 60)
    @github_client_id = Rails.configuration.x.github.client_id
    Rails.configuration.x.github.client_id = "test-client"
    @project = make_project(@user)
    @project.update_columns(repo_url: "https://github.com/octo/cat")
    connect_hackatime(@user)
    HourEntry.create!(user: @user, local_date: @today - 1, seconds: 1800, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8), recorded_at: 2.days.ago)
    HourEntry.create!(user: @user, local_date: @today, seconds: 3600, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8), recorded_at: 1.hour.ago)
    GithubConnection.create!(user: @user, github_uid: "5150", login: "octo", access_token: "gho_secret", scopes: "read:user", connected_at: Time.current)
    @cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    sign_in_as @user
  end

  teardown do
    Rails.cache = @cache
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

  # Runs the block with GitHub answering `commits` (times); every `since` call is recorded in `calls` with its fresh: flag.
  def with_github(commits: [], status: :ok, calls: [])
    result = Github::Result.new(status: status, commits: commits.map { |at| { message: "A commit", at: at.to_f } }, repo: "octo/cat")
    stub_method(Github::Commits, :since, ->(**args) { calls << args[:fresh]; result }) do
      stub_method(Github::Commits, :today, ->(**) { result }) { yield }
    end
  end

  test "the poll asks GitHub fresh and says the commit is still due" do
    calls = []
    with_github(calls: calls) { get poll_commits_path }
    assert_response :success
    assert_equal({ "checked" => true, "committed" => false }, response.parsed_body)
    assert_equal [ true ], calls, "one call, skipping the one-minute cache"
  end

  test "the poll says committed once a commit has shown up" do
    with_github(commits: [ 1.minute.ago ]) { get poll_commits_path }
    assert_equal({ "checked" => true, "committed" => true }, response.parsed_body)
  end

  test "a second poll inside 55 seconds does not reach GitHub at all, however many tabs ask" do
    calls = []
    with_github(calls: calls) do
      get poll_commits_path
      get poll_commits_path
      assert_equal({ "checked" => false, "committed" => false }, response.parsed_body)
      travel 50.seconds
      get poll_commits_path
      assert_equal 1, calls.size
      travel 6.seconds
      get poll_commits_path
      assert_equal({ "checked" => true, "committed" => false }, response.parsed_body)
    end
    assert_equal [ true, true ], calls
  end

  test "the poll needs a signed-in player" do
    reset!
    get poll_commits_path
    assert_not_equal 200, response.status
  end

  test "commit-watch is attached to the commit step only while GitHub is asked for the commit" do
    with_github { get dashboard_path }
    assert_select ".stage__next[data-step='commit'] [data-controller='commit-watch'][data-commit-watch-poll-url-value='#{poll_commits_path}']", 1
    assert_select "#commit-dialog [data-controller='commit-watch']", 0
  end

  test "commit-watch is not attached once the commit is in, or when GitHub is not being asked" do
    with_github(commits: [ 1.minute.ago ]) { get dashboard_path }
    assert_select "[data-controller='commit-watch']", 0

    with_github(status: :no_connection) { get dashboard_path }
    assert_select ".stage__next[data-step='commit']", 1
    assert_select "[data-controller='commit-watch']", 0, "connect step"

    stub_method(Github::Api, :get, ->(*, **) { [ 200, "[]" ] }) { with_github(status: :no_repo) { get dashboard_path } }
    assert_select "[data-controller='commit-watch']", 0, "pick-your-repo step"

    @user.update_columns(github_opt_out_at: Time.current)
    with_github { get dashboard_path }
    assert_select "[data-controller='commit-watch']", 0, "manual mode"
  end

  test "a link to another git host is the manual mode: no watching" do
    @project.update_columns(repo_url: "https://gitlab.com/octo/cat")
    with_github { get dashboard_path }
    assert_select "[data-controller='commit-watch']", 0
  end
end
