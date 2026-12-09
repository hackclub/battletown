require "test_helper"

class Github::CommitsTest < ActiveSupport::TestCase
  DATE = Date.new(2026, 11, 14)

  setup do
    @user = User.create!(hca_uid: "ident!gh-#{SecureRandom.hex(6)}")
    @user.update_columns(time_zone: "UTC")
    @project = Project.new(repo_url: "https://github.com/octo/cat")
  end

  def connect(login: "octo")
    GithubConnection.create!(user: @user, github_uid: "1234", login: login, access_token: "gho_secret", scopes: "read:user", connected_at: Time.current)
  end

  def today(**options) = Github::Commits.today(user: @user.reload, project: @project, date: DATE, **options)

  def commit_row(login:, at:, message: "Add a thing\n\nmore")
    { "sha" => SecureRandom.hex(4), "author" => { "login" => login }, "commit" => { "message" => message, "committer" => { "date" => at.iso8601 } } }
  end

  test "without a connection no commits are found" do
    assert_equal :no_connection, today.status
    assert_equal 0, today.count
  end

  test "a connected player whose project has no GitHub link gets no_repo" do
    connect
    @project.repo_url = nil
    assert_equal :no_repo, today.status
  end

  test "a connected player whose project's link is on another git host gets not_github and GitHub is never asked" do
    connect
    @project.repo_url = "https://gitlab.com/octo/cat"
    result = nil
    calls = stub_method(Github::Api, :get, ->(*) { [ 200, "[]" ] }) { result = today }
    assert_equal :not_github, result.status
    assert_empty calls
  end

  test "it asks GitHub with the player's token and keeps only their own commits" do
    connect
    rows = [ commit_row(login: "octo", at: Time.utc(2026, 11, 14, 9)), commit_row(login: "someone-else", at: Time.utc(2026, 11, 14, 10)) ]
    seen = nil
    calls = stub_method(Github::Api, :get, ->(path, **options) { seen = [ path, options ]; [ 200, JSON.generate(rows) ] }) { @result = today }
    assert_equal 1, calls.size
    assert_match %r{\A/repos/octo/cat/commits\?}, seen.first
    assert_includes seen.first, "author=octo"
    assert_equal "gho_secret", seen.last[:token]
    assert_equal :ok, @result.status
    assert_equal [ "Add a thing" ], @result.commits.map { |commit| commit[:message] }
  end

  test "an error or a rejected token is no commits found, never an exception" do
    connection = connect
    stub_method(Github::Api, :get, ->(*, **) { [ 401, "{}" ] }) { assert_equal :error, today.status }
    assert connection.reload.needs_reconnect?
    assert_equal :no_connection, today.status
    connection.update!(needs_reconnect: false)
    stub_method(Github::Api, :get, ->(*, **) { raise "boom" }) { assert_equal :error, today.status }
    stub_method(Github::Api, :get, ->(*, **) { [ 200, "not json" ] }) { assert_equal :error, today.status }
  end

  test "the uncommitted clock's lookup (since) also drops a teammate's commit" do
    connect
    rows = [ commit_row(login: "octo", at: Time.utc(2026, 11, 14, 9)), commit_row(login: "someone-else", at: Time.utc(2026, 11, 14, 11)) ]
    result = nil
    stub_method(Github::Api, :get, ->(*, **) { [ 200, JSON.generate(rows) ] }) { result = Github::Commits.since(user: @user.reload, project: @project, from: Time.utc(2026, 11, 14), fresh: true) }
    assert_equal 1, result.count
    assert_equal Time.utc(2026, 11, 14, 9).to_f, result.commits.first[:at]
  end

  test "the development fake keeps the player's commits and drops a teammate's" do
    user = @user
    Github::DevFake.reset!(user)
    GithubConnection.create!(user: user, github_uid: "88#{user.id}", login: Github::DevFake::LOGIN, access_token: Github::DevFake::TOKEN, scopes: "read:user", connected_at: Time.current)
    previous = Rails.configuration.x.github.dev_fake
    Rails.configuration.x.github.dev_fake = true
    Github::DevFake.add_commit!(user, at: Time.utc(2026, 11, 14, 9))
    assert_equal 2, Github::DevFake.commits(user).size
    result = Github::Commits.today(user: user.reload, project: @project, date: DATE)
    assert_equal 1, result.count
    assert_equal [ "Fake commit 1" ], result.commits.map { |c| c[:message] }
  ensure
    Rails.configuration.x.github.dev_fake = previous
    Github::DevFake.reset!(user)
  end

  test "a 404 is not_found (private, renamed or gone), not a plain error" do
    connect
    stub_method(Github::Api, :get, ->(*, **) { [ 404, "{}" ] }) do
      result = today
      assert_equal :not_found, result.status
      assert_equal "octo/cat", result.repo
    end
  end

  test "the page render asks quickly and Check again (fresh) keeps the normal timeouts" do
    connect
    seen = []
    stub_method(Github::Api, :get, ->(*, **options) { seen << options[:quick]; [ 200, "[]" ] }) do
      today(quick: true)
      today(fresh: true)
    end
    assert_equal [ true, false ], seen
  end

  test "an error answer is kept for the minute like any other" do
    connect
    calls = stub_method(Github::Api, :get, ->(*, **) { [ nil, nil ] }) do
      Rails.cache.clear
      store = ActiveSupport::Cache::MemoryStore.new
      stub_method(Rails, :cache, -> { store }) { 2.times { assert_equal :error, today.status } }
    end
    assert_equal 1, calls.size
  end
end
