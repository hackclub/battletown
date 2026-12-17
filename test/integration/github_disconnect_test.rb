require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# Disconnecting GitHub (GithubConnectionsController#destroy): only the player's own connection row goes, and the dashboard then shows the never-connected state.
class GithubDisconnectTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include HackatimeHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30, pace_minutes: 60)
    @client_id = Rails.configuration.x.github.client_id
    @client_secret = Rails.configuration.x.github.client_secret
    Rails.configuration.x.github.client_id = "test-client"
    Rails.configuration.x.github.client_secret = "test-secret"
    @project = make_project(@user)
    connect_hackatime(@user)
    HourEntry.create!(user: @user, local_date: @today - 1, seconds: 1800, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8), recorded_at: 2.days.ago)
    HourEntry.create!(user: @user, local_date: @today, seconds: 3600, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8), recorded_at: 1.hour.ago)
  end

  teardown do
    Rails.configuration.x.github.client_id = @client_id
    Rails.configuration.x.github.client_secret = @client_secret
    stop_fake_hackatime
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def connect(user, uid:, login:)
    GithubConnection.create!(user: user, github_uid: uid, login: login, access_token: "gho_secret", scopes: "read:user", connected_at: Time.current)
  end

  test "signed out: nothing happens and the connection stays" do
    connection = connect(@user, uid: "5150", login: "octo")
    delete disconnect_github_path
    assert_response :redirect
    assert GithubConnection.exists?(connection.id)
  end

  test "deletes the player's own connection only, and goes back to the pop-up" do
    mine = connect(@user, uid: "5150", login: "octo")
    other_user = User.where.not(id: @user.id).first
    theirs = connect(other_user, uid: "5151", login: "cat")
    sign_in_as @user
    revoked = nil
    stub_method(Github::Api, :revoke_grant, ->(token:) { revoked = token; true }) { delete disconnect_github_path }
    assert_redirected_to dashboard_path(commit: 1)
    assert_response :see_other
    assert_not GithubConnection.exists?(mine.id)
    assert GithubConnection.exists?(theirs.id)
    assert_equal "gho_secret", revoked
  end

  test "keeps hours, projects and the repository link" do
    connect(@user, uid: "5150", login: "octo")
    @project.update_columns(repo_url: "https://github.com/octo/cat")
    sign_in_as @user
    stub_method(Github::Api, :revoke_grant, ->(token:) { false }) do
      assert_no_difference([ "Project.count", "HourEntry.count" ]) { delete disconnect_github_path }
    end
    assert_equal "https://github.com/octo/cat", @project.reload.repo_url
  end

  test "disconnecting with no connection is harmless" do
    sign_in_as @user
    delete disconnect_github_path
    assert_redirected_to dashboard_path(commit: 1)
  end

  test "a failed revoke at GitHub never blocks the disconnect" do
    mine = connect(@user, uid: "5150", login: "octo")
    sign_in_as @user
    stub_method(Github::Api, :revoke_grant, ->(token:) { false }) { delete disconnect_github_path }
    assert_not GithubConnection.exists?(mine.id)
  end

  test "after disconnecting, the pop-up is the never-connected state with a Connect GitHub button and no disconnect control" do
    connect(@user, uid: "5150", login: "octo")
    sign_in_as @user
    stub_method(Github::Api, :revoke_grant, ->(token:) { true }) { delete disconnect_github_path }
    get dashboard_path(commit: 1)
    assert_response :success
    assert_select "dialog#commit-dialog form[action='/auth/github'] button.btn[data-variant=primary]", "Connect GitHub"
  end

  test "from Settings it goes back to Settings, not to the commit pop-up" do
    connect(@user, uid: "5150", login: "octo")
    sign_in_as @user
    stub_method(Github::Api, :revoke_grant, ->(token:) { true }) { delete disconnect_github_path(from: "settings") }
    assert_redirected_to settings_path(anchor: "github")
    assert_equal "Disconnected.", flash[:notice]
    assert_nil @user.reload.github_connection
  end

  test "inside the Settings pop-up the sections are drawn again with a note and no redirect" do
    connect(@user, uid: "5150", login: "octo")
    sign_in_as @user
    stub_method(Github::Api, :revoke_grant, ->(token:) { true }) do
      delete disconnect_github_path(from: "settings"), headers: { "Turbo-Frame" => "settings_github" }
    end
    assert_response :success
    assert_select "section#github .settings-saved", /Disconnected\./
    assert_select "section#github", /Not connected/
  end

  test "Settings shows the connected account with a confirm step, and Not connected otherwise" do
    sign_in_as @user
    get settings_path
    assert_select "section#github", /Not connected/
    assert_select "section#github form", 0
    connect(@user, uid: "5150", login: "octo")
    get settings_path
    assert_select "section#github", /@octo/
    assert_select "section#github img.avatar__img[src^='https://avatars.githubusercontent.com/u/5150'][width='96'][height='96'][loading=lazy][alt='']", 1
    assert_select "section#github details form[action^='#{disconnect_github_path}'] input[name=_method][value=delete]", 1
    get settings_path, headers: { "Turbo-Frame" => "settings" }
    assert_select "turbo-frame#settings_github section#github", 1
  end

  test "the commit pop-up has no disconnect control" do
    connect(@user, uid: "5150", login: "octo")
    sign_in_as @user
    result = Github::Result.new(status: :no_repo, commits: [], repo: nil)
    stub_method(Github::Commits, :since, ->(**) { result }) do
      stub_method(Github::Commits, :today, ->(**) { result }) do
        stub_method(Github::Api, :get, ->(*, **) { [ 200, "[]" ] }) do
          get dashboard_path(commit: 1)
          assert_select "dialog#commit-dialog form[action^='#{disconnect_github_path}']", 0
        end
      end
    end
  end
end
