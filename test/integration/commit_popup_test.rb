require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# The dashboard's commit pop-up in its three steps (1 Connect GitHub, 2 Pick your repo, 3 Commit), the Save button of step 2 (CommitsController#repo) and the
# paste-a-link form under it for a public repository GitHub leaves out of the list (CommitsController#repo_paste).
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

  # The commit DM's button links to /dashboard?commit=1: the page then renders the existing commit dialog open on load.
  test "/dashboard?commit=1 renders the commit dialog set to open on load" do
    with_github(status: :no_connection) do
      popup
      assert_select "dialog#commit-dialog[data-modal-auto-open-value=true]", 1
    end
    assert_equal "/dashboard?commit=1", Notifications::Links.dashboard_commit.delete_prefix(Notifications::Links.base)
  end

  def popup
    sign_in_as @user
    get dashboard_path(commit: 1)
    assert_response :success
  end

  def current_step = css_select("dialog#commit-dialog .commit-steps__step--current .commit-steps__label").map { |node| node.text.strip }

  test "not connected: step 1, Connect GitHub, no Skip" do
    with_github(status: :no_connection) { popup }
    assert_equal [ "Connect GitHub" ], current_step
    assert_select "dialog#commit-dialog .commit-steps__step", 3
    assert_select "dialog#commit-dialog .commit-steps__step--done", 0
    assert_select "dialog#commit-dialog form[action='/auth/github'] button.btn[data-variant=primary]", "Connect GitHub"
    assert_select "dialog#commit-dialog", text: /Skip for now/, count: 0
    assert_select "dialog#commit-dialog select", 0
    assert_select "dialog#commit-dialog form[action='#{commit_opt_out_path}']", 1
  end

  test "connected, no repository: step 2 lists the player's repositories newest first, with Save and the public-only line" do
    connect_github
    with_github { popup }
    assert_equal [ "Pick your repo" ], current_step
    assert_select "dialog#commit-dialog .commit-steps__step--done", 1
    assert_select "dialog#commit-dialog form[action='#{commit_repo_path}'] select[name=repo] option[value]", 3 do |options|
      assert_equal [ "", "octo/newest", "octo/older" ], options.map { |option| option["value"] }
    end
    assert_select "dialog#commit-dialog form[action='#{commit_repo_path}'] button.btn[data-variant=primary]", "Save"
    assert_select "dialog#commit-dialog", /Only public repositories show here\./
    assert_select "dialog#commit-dialog", text: /Skip for now/, count: 0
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
    assert_equal "/user/repos?page=1&per_page=100&sort=pushed", seen.first
    assert_equal true, seen.last[:quick], "the page render never waits long on GitHub"
    assert_equal "gho_secret", seen.last[:token]
  end

  test "an empty list or a GitHub error says so briefly and offers I don't use GitHub underneath" do
    connect_github
    with_github(rows: []) { popup }
    assert_equal [ "Pick your repo" ], current_step
    assert_select "dialog#commit-dialog select", 0
    assert_select "dialog#commit-dialog", /didn't find a public repository/
    assert_select "dialog#commit-dialog", text: /Skip for now/, count: 0
    assert_select "dialog#commit-dialog form[action='#{commit_opt_out_path}'] button.btn[data-size=sm][data-variant=ghost]", "I don't use GitHub"
    with_github(code: 500, rows: {}) { get dashboard_path(commit: 1) }
    assert_select "dialog#commit-dialog select", 0
    assert_select "dialog#commit-dialog", /couldn't reach GitHub/
    assert_select "dialog#commit-dialog", text: /Skip for now|or skip/, count: 0
    assert_select "dialog#commit-dialog form[action='#{commit_opt_out_path}'] button.btn[data-size=sm][data-variant=ghost]", "I don't use GitHub"
  end

  test "with a repository: step 3, Check again" do
    connect_github
    @project.update!(repo_url: "https://github.com/octo/cat")
    with_github(status: :ok) { popup }
    assert_equal [ "Commit" ], current_step
    assert_select "dialog#commit-dialog .commit-steps__step--done", 2
    assert_select "dialog#commit-dialog form[action='#{check_commits_path}'] button.btn[data-variant=primary]", "Check again"
    assert_select "dialog#commit-dialog", text: /Skip for now/, count: 0
  end

  test "step 3 with no commit found says a git email not linked to GitHub can hide one, with a link to the player's email settings" do
    connect_github
    @project.update!(repo_url: "https://github.com/octo/cat")
    with_github(status: :ok) { popup }
    assert_select "dialog#commit-dialog p.muted", /Pushed but not showing\? Your git email may not be linked to your GitHub account\./
    assert_select "dialog#commit-dialog p.muted a[href='https://github.com/settings/emails'][target=_blank][rel~=noopener]", "GitHub account"
  end

  test "GitHub answering 404 says it can't see the repository and keeps the small I don't use GitHub link" do
    connect_github
    @project.update!(repo_url: "https://github.com/octo/cat")
    with_github(status: :not_found) { popup }
    assert_equal [ "Commit" ], current_step
    assert_select "dialog#commit-dialog", /We can't see octo\/cat\. Is it public, and still at that address\?/
    assert_select "dialog#commit-dialog", text: /couldn't reach GitHub/, count: 0
    assert_select "dialog#commit-dialog form[action='#{commit_opt_out_path}'] button.btn[data-size=sm][data-variant=ghost]", "I don't use GitHub"
    assert_select "dialog#commit-dialog form[action='#{check_commits_path}'] button.btn[data-variant=primary]", "Check again"
  end

  test "a GitHub error is not uncommitted time: the commit step is not due, and the pop-up says it couldn't reach GitHub" do
    connect_github
    @project.update!(repo_url: "https://github.com/octo/cat")
    with_github(status: :error) do
      sign_in_as @user
      get dashboard_path
      assert_select ".stage__next[data-step='commit']", 0
      assert_select "dialog#commit-dialog", 0
      get dashboard_path(commit: 1)
      assert_select "dialog#commit-dialog", /couldn't reach GitHub/
      assert_select "dialog#commit-dialog", text: /Your commit is in/, count: 0
      assert_select "dialog#commit-dialog form[action='#{check_commits_path}'] button.btn[data-variant=primary]", "Check again"
      assert_select "dialog#commit-dialog form[action='#{commit_opt_out_path}'] button.btn[data-size=sm][data-variant=ghost]", "I don't use GitHub"
    end
  end

  test "every state's main button is the same plain primary button in the same wrapper" do
    connect_github
    states = { no_connection: "Connect GitHub", no_repo: "Save", ok: "Check again" }
    states.each do |status, label|
      with_github(status: status) { popup }
      assert_select "dialog#commit-dialog .boosts__actions button.btn[data-variant=primary]:not([data-size=lg]):not([data-size=sm])", label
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

  test "step 2 offers pasting a public repository's link, in the list, empty-list and GitHub-error states alike" do
    connect_github
    with_github { popup }
    assert_select "dialog#commit-dialog details.boosts__paste:not([open]) summary", "Repo not in the list? Paste its link"
    assert_select "dialog#commit-dialog form[action='#{commit_repo_paste_path}'] input[type=text][name=repo_input]", 1
    assert_select "dialog#commit-dialog form[action='#{commit_repo_paste_path}'] button.btn[data-variant=primary]", "Save"
    assert_select "dialog#commit-dialog", /Public repositories only\. Org repos work if the repository is public\./
    with_github(rows: []) { get dashboard_path(commit: 1) }
    assert_select "dialog#commit-dialog details.boosts__paste[open] form[action='#{commit_repo_paste_path}']", 1
    assert_select "dialog#commit-dialog", /paste the link to a public repository/
    with_github(code: 500, rows: {}) { get dashboard_path(commit: 1) }
    assert_select "dialog#commit-dialog details.boosts__paste[open] form[action='#{commit_repo_paste_path}']", 1
  end

  # Runs the block with GitHub answering GET /repos/... with `code` and `body` (a Hash, as JSON); the paths asked are added to `paths`.
  def with_repo_lookup(code: 200, body: { "full_name" => "hackclub/cat", "private" => false }, paths: [], options: [])
    stub_method(Github::Api, :get, ->(path, **opts) { paths << path; options << opts; [ code, code ? JSON.generate(body) : nil ] }) { yield }
  end

  def paste(input)
    sign_in_as @user
    post commit_repo_paste_path, params: { repo_input: input }
  end

  test "pasting owner/name saves the repository's own name, found with the player's token" do
    connect_github
    paths = []
    options = []
    with_repo_lookup(body: { "full_name" => "HackClub/Cat", "private" => false }, paths: paths, options: options) { paste(" hackclub/cat ") }
    assert_redirected_to dashboard_path(commit: 1)
    assert_equal "https://github.com/hackclub/cat", @project.reload.repo_url
    assert_equal [ "/repos/hackclub/cat" ], paths
    assert_equal "gho_secret", options.first[:token]
    assert_not options.first[:quick], "a save keeps the normal timeouts"
  end

  test "pasting a GitHub link, however it is spelt, saves it" do
    connect_github
    [ "https://github.com/hackclub/cat", "HTTPS://www.GitHub.com/HackClub/Cat.git/", "github.com/hackclub/cat" ].each do |input|
      @project.update_columns(repo_url: nil)
      with_repo_lookup { paste(input) }
      assert_equal "https://github.com/hackclub/cat", @project.reload.repo_url, input
    end
  end

  test "a repository GitHub can't show is refused as private or misspelt" do
    connect_github
    with_repo_lookup(code: 404, body: { "message" => "Not Found" }) { paste("hackclub/nope") }
    assert_redirected_to dashboard_path(commit: 1)
    assert_nil @project.reload.repo_url
    assert_match(/private, or the name may be misspelt/, flash[:alert])
  end

  test "a private repository is refused even when GitHub shows it to the player" do
    connect_github
    with_repo_lookup(body: { "full_name" => "hackclub/secret", "private" => true }) { paste("hackclub/secret") }
    assert_nil @project.reload.repo_url
    assert_match(/Only public repositories work/, flash[:alert])
  end

  test "GitHub having no answer says it is busy and saves nothing" do
    connect_github
    with_repo_lookup(code: nil) { paste("hackclub/cat") }
    assert_nil @project.reload.repo_url
    assert_equal "GitHub is busy right now. Try again in a minute.", flash[:alert]
  end

  test "GitHub rejecting the player's token asks them to connect again" do
    connection = connect_github
    with_repo_lookup(code: 401) { paste("hackclub/cat") }
    assert_nil @project.reload.repo_url
    assert connection.reload.needs_reconnect?
    assert_match(/Connect GitHub again/, flash[:alert])
  end

  test "a link to another host, a deep link or something that is no repository is refused without asking GitHub" do
    connect_github
    paths = []
    with_repo_lookup(paths: paths) do
      sign_in_as @user
      [ "https://gitlab.com/hackclub/cat", "https://github.com/hackclub/cat/tree/main", "https://github.com/hackclub", "git@github.com:hackclub/cat.git", "bad name/with space", "" ].each do |input|
        post commit_repo_paste_path, params: { repo_input: input }
        assert_redirected_to dashboard_path(commit: 1)
        assert_nil @project.reload.repo_url, input.inspect
        assert_match(/Paste a link to a GitHub repository/, flash[:alert], input.inspect)
      end
    end
    assert_empty paths
  end

  test "pasting needs an active project" do
    connect_github
    @project.update_columns(active: false)
    paths = []
    with_repo_lookup(paths: paths) { paste("hackclub/cat") }
    assert_redirected_to dashboard_path(commit: 1)
    assert_equal "Pick a project first.", flash[:alert]
    assert_empty paths
  end

  test "pasting needs a GitHub connection" do
    with_repo_lookup { paste("hackclub/cat") }
    assert_nil @project.reload.repo_url
    assert_match(/Connect GitHub again/, flash[:alert])
  end

  test "pasting needs a signed-in player" do
    post commit_repo_paste_path, params: { repo_input: "hackclub/cat" }
    assert_redirected_to root_path
  end

  test "a player can paste only once every few seconds" do
    connect_github
    cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    paths = []
    with_repo_lookup(code: 404, body: {}, paths: paths) do
      paste("hackclub/nope")
      post commit_repo_paste_path, params: { repo_input: "hackclub/cat" }
    end
    assert_equal [ "/repos/hackclub/nope" ], paths
    assert_equal "Hold on a few seconds before trying again.", flash[:alert]
    assert_nil @project.reload.repo_url
  ensure
    Rails.cache = cache
  end

  test "development's fake GitHub lists a few repositories" do
    assert_operator Github::DevFake.repos.size, :>=, 3
    assert Github::DevFake.repos.all? { |name| Projects::RepoUrl.normalize("https://github.com/#{name}") }
  end

  # --- "I don't use GitHub": a git link and an "I've committed" button instead of commits found on GitHub ---

  def opt_out!
    sign_in_as @user
    post commit_opt_out_path
  end

  def manual_popup
    get dashboard_path(commit: 1)
    assert_response :success
  end

  test "step 1 offers I don't use GitHub as a small quiet button underneath Connect GitHub, outside the main button's row" do
    with_github(status: :no_connection) { popup }
    assert_select "dialog#commit-dialog .boosts__actions form[action='/auth/github'] button.btn[data-variant=primary]", "Connect GitHub"
    assert_select "dialog#commit-dialog .boosts__actions form[action='#{commit_opt_out_path}']", 0
    assert_select "dialog#commit-dialog form[action='#{commit_opt_out_path}'] button.btn[data-size=sm][data-variant=ghost]", "I don't use GitHub"
    assert_select "dialog#commit-dialog form[action='#{commit_opt_out_path}'] button.btn[data-variant=primary]", 0
    html = response.body
    assert_operator html.index("action=\"#{commit_opt_out_path}\""), :>, html.index("action=\"/auth/github\"")
    assert_select "dialog#commit-dialog", text: /Skip for now/, count: 0
  end

  test "the commit check failing on step 3 offers I don't use GitHub underneath Check again" do
    connect_github
    @project.update!(repo_url: "https://github.com/octo/cat")
    with_github(status: :error) { popup }
    assert_select "dialog#commit-dialog", /couldn't reach GitHub/
    assert_select "dialog#commit-dialog form[action='#{commit_opt_out_path}'] button.btn[data-size=sm][data-variant=ghost]", "I don't use GitHub"
    assert_select "dialog#commit-dialog", text: /Skip for now/, count: 0
  end

  test "a connected player with no usable repository can opt out and gets the paste-a-link steps" do
    connect_github
    sign_in_as @user
    post commit_opt_out_path
    assert @user.reload.github_opted_out?
    manual_popup
    assert_equal [ "Git link" ], current_step
    assert_select "dialog#commit-dialog .commit-steps__step", 2
    assert_select "dialog#commit-dialog form[action='/auth/github'] button.btn[data-size=sm][data-variant=ghost]", "Connect GitHub instead"
  end

  test "choosing it is remembered, and the pop-up stays in that mode" do
    assert_nil @user.github_opt_out_at
    opt_out!
    assert_redirected_to dashboard_path(commit: 1)
    assert @user.reload.github_opt_out_at.present?
    assert @user.github_opted_out?
    2.times do
      manual_popup
      assert_select "dialog#commit-dialog .commit-steps__step", 2
      assert_equal [ "Git link" ], current_step
    end
  end

  test "connecting GitHub clears it" do
    opt_out!
    assert @user.reload.github_opted_out?
    connect_github
    assert_nil @user.reload.github_opt_out_at
    assert_not @user.github_opted_out?
    with_github(status: :no_repo) { get dashboard_path(commit: 1) }
    assert_equal [ "Pick your repo" ], current_step
  end

  test "opted out with no git link: paste it, two steps, a way back to GitHub" do
    opt_out!
    manual_popup
    assert_equal [ "Git link" ], current_step
    assert_select "dialog#commit-dialog .commit-steps__step--done", 0
    assert_select "dialog#commit-dialog .boosts__big", "Paste your git link."
    assert_select "dialog#commit-dialog form[action='#{commit_link_path}'] input[type=url][name=repo_url]"
    assert_select "dialog#commit-dialog form[action='#{commit_link_path}'] label", "Your project's git link"
    assert_select "dialog#commit-dialog form[action='#{commit_link_path}'] button.btn[data-variant=primary]", "Save"
    assert_select "dialog#commit-dialog form[action='/auth/github'] button", "Connect GitHub instead"
    assert_select "dialog#commit-dialog", text: /Skip for now/, count: 0
    assert_select "dialog#commit-dialog form[action='#{committed_commit_path}']", 0
  end

  test "pasting a GitLab link saves it and moves to the commit step" do
    opt_out!
    post commit_link_path, params: { repo_url: "  HTTPS://GitLab.com/octo/Space-Farm.git/ " }
    assert_redirected_to dashboard_path(commit: 1)
    assert_equal "https://gitlab.com/octo/Space-Farm", @project.reload.repo_url
    manual_popup
    assert_equal [ "Commit" ], current_step
    assert_select "dialog#commit-dialog .commit-steps__step--done", 1
    assert_select "dialog#commit-dialog .boosts__big", "Commit your work."
    assert_select "dialog#commit-dialog", /gitlab\.com\/octo\/Space-Farm/
    assert_select "dialog#commit-dialog .boosts__actions form[action='#{committed_commit_path}'] button.btn[data-variant=primary]", "I've committed"
    assert_select "dialog#commit-dialog", text: /Skip for now/, count: 0
  end

  test "a link that is not a repository link is refused and nothing is saved" do
    opt_out!
    [ "not a link", "https://gitlab.com/onlyone", "http://gitlab.com/a/b", "https://user:pw@gitlab.com/a/b", "https://gitlab.com/a/b?x=1", "javascript:alert(1)", "" ].each do |bad|
      post commit_link_path, params: { repo_url: bad }
      assert_redirected_to dashboard_path(commit: 1)
      assert_nil @project.reload.repo_url, bad.inspect
      assert flash[:alert].present?, bad.inspect
    end
  end

  test "I've committed restarts the uncommitted clock like a found commit, and the pop-up no longer asks" do
    @project.update!(repo_url: "https://codeberg.org/octo/cat")
    opt_out!
    manual_popup
    assert_select "dialog#commit-dialog form[action='#{committed_commit_path}']"
    assert_difference -> { CommitSkip.where(kind: "committed").count }, 1 do
      post committed_commit_path
    end
    assert_redirected_to dashboard_path(commit: 1)
    skip = CommitSkip.where(user_id: @user.id).order(:id).last
    assert_equal [ @project.id, "committed" ], [ skip.project_id, skip.kind ]
    assert_in_delta Time.current.to_f, skip.created_at.to_f, 5
    assert_equal skip.created_at, CommitSkip.last_at(user_id: @user.id, project_id: @project.id)
    assert_equal 0, Dashboard::Presenter.new(user: @user.reload).commit_progress.uncommitted_seconds
    get dashboard_path(commit: 1)
    assert_select "dialog#commit-dialog form[action='#{committed_commit_path}']", 0
    assert_select "dialog#commit-dialog", /Your commit is in/
  end

  test "I've committed needs a git link, and a player whose commits can be found cannot use it" do
    opt_out!
    assert_no_difference "CommitSkip.count" do
      post committed_commit_path
    end
    @project.update!(repo_url: "https://github.com/octo/cat")
    connect_github
    assert_no_difference "CommitSkip.count" do
      with_github(status: :ok) { post committed_commit_path }
    end
  end

  test "a connected player whose project's link is on another host gets the same two steps, with no way back to GitHub" do
    connect_github
    @project.update!(repo_url: "https://gitlab.com/octo/cat")
    with_github(status: :not_github) { popup }
    assert_select "dialog#commit-dialog .commit-steps__step", 2
    assert_equal [ "Commit" ], current_step
    assert_select "dialog#commit-dialog form[action='#{committed_commit_path}'] button", "I've committed"
    assert_select "dialog#commit-dialog form[action='/auth/github']", 0
    assert_select "dialog#commit-dialog form[action='#{check_commits_path}']", 0
    assert_difference -> { CommitSkip.where(kind: "committed").count }, 1 do
      with_github(status: :not_github) { post committed_commit_path }
    end
  end

  test "opting out needs a signed-in player" do
    post commit_opt_out_path
    assert_redirected_to root_path
  end
end
