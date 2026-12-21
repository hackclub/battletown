require "test_helper"

class Github::ReposTest < ActiveSupport::TestCase
  setup do
    @github_client_id = Rails.configuration.x.github.client_id
    Rails.configuration.x.github.client_id = "test-client"
    @user = User.create!(hca_uid: "ident!gh-#{SecureRandom.hex(6)}")
  end

  teardown { Rails.configuration.x.github.client_id = @github_client_id }

  def connect = GithubConnection.create!(user: @user, github_uid: "1234", login: "octo", access_token: "gho_secret", scopes: "read:user", connected_at: Time.current)

  test "without a connection there is no list" do
    assert_equal :no_connection, Github::Repos.for(user: @user).status
  end

  test "it keeps GitHub's order and drops names a project could not use" do
    connect
    rows = [ { "full_name" => "octo/b" }, { "full_name" => "octo/a" }, { "full_name" => "octo/b" }, { "full_name" => "not a repo" } ]
    stub_method(Github::Api, :get, ->(*, **) { [ 200, JSON.generate(rows) ] }) do
      assert_equal %w[octo/b octo/a], Github::Repos.for(user: @user.reload).names
    end
  end

  test "an error, bad JSON or a rejected token is :error, and a rejected token needs a reconnect" do
    connection = connect
    stub_method(Github::Api, :get, ->(*, **) { [ 500, "{}" ] }) { assert_equal :error, Github::Repos.for(user: @user.reload).status }
    stub_method(Github::Api, :get, ->(*, **) { [ 200, "nope" ] }) { assert_equal :error, Github::Repos.for(user: @user.reload).status }
    stub_method(Github::Api, :get, ->(*, **) { raise "boom" }) { assert_equal :error, Github::Repos.for(user: @user.reload).status }
    stub_method(Github::Api, :get, ->(*, **) { [ 401, "{}" ] }) { assert_equal :error, Github::Repos.for(user: @user.reload).status }
    assert connection.reload.needs_reconnect?
  end

  def page_of(count, from: 0) = Array.new(count) { |i| { "full_name" => "octo/repo-#{from + i}" } }

  test "it reads up to three pages of 100, newest first, and no more" do
    connect
    paths = []
    stub_method(Github::Api, :get, ->(path, **) { paths << path; [ 200, JSON.generate(page_of(100, from: (paths.size - 1) * 100)) ] }) do
      names = Github::Repos.for(user: @user.reload).names
      assert_equal 300, names.size
      assert_equal "octo/repo-0", names.first
      assert_equal "octo/repo-299", names.last
    end
    assert_equal 3, paths.size
    assert_equal %w[1 2 3], paths.map { |path| path[/page=(\d+)/, 1] }
  end

  test "a short page ends it" do
    connect
    paths = []
    stub_method(Github::Api, :get, ->(path, **) { paths << path; [ 200, JSON.generate(paths.size == 1 ? page_of(100) : page_of(5, from: 100)) ] }) do
      assert_equal 105, Github::Repos.for(user: @user.reload).names.size
    end
    assert_equal 2, paths.size
  end

  test "a failure on a later page is :error, never a half list" do
    connect
    calls = 0
    stub_method(Github::Api, :get, ->(*, **) { calls += 1; calls == 1 ? [ 200, JSON.generate(page_of(100)) ] : [ nil, nil ] }) do
      result = Github::Repos.for(user: @user.reload)
      assert_equal :error, result.status
      assert_empty result.names
    end
  end

  test "the page render asks quickly, the repository save keeps the normal timeouts" do
    connect
    seen = []
    stub_method(Github::Api, :get, ->(*, **options) { seen << options[:quick]; [ 200, JSON.generate(page_of(1)) ] }) do
      Github::Repos.for(user: @user.reload, quick: true)
      Rails.cache.clear
      Github::Repos.include?(user: @user.reload, name: "octo/repo-0")
    end
    assert_equal [ true, false ], seen
  end

  def lookup(name: "octo/cat") = Github::Repos.public_repo(user: @user.reload, name: name)
  def repo_body(full_name: "Octo/Cat", private: false) = JSON.generate("full_name" => full_name, "private" => private)

  test "public_repo asks GET /repos/{owner}/{repo} with the player's token and the normal timeouts, and gives GitHub's own spelling" do
    connect
    seen = nil
    stub_method(Github::Api, :get, ->(path, **options) { seen = [ path, options ]; [ 200, repo_body ] }) do
      result = lookup
      assert_equal :ok, result.status
      assert_equal "Octo/Cat", result.name
    end
    assert_equal "/repos/octo/cat", seen.first
    assert_equal "gho_secret", seen.last[:token]
    assert_not seen.last[:quick]
  end

  test "public_repo: a private repository or a 404 is :not_found" do
    connect
    stub_method(Github::Api, :get, ->(*, **) { [ 200, repo_body(private: true) ] }) { assert_equal :not_found, lookup.status }
    stub_method(Github::Api, :get, ->(*, **) { [ 404, "{}" ] }) { assert_equal :not_found, lookup.status }
    stub_method(Github::Api, :get, ->(*, **) { [ 200, JSON.generate("full_name" => "octo/cat") ] }) { assert_equal :not_found, lookup.status }
  end

  test "public_repo: no answer, a server error or bad JSON is :busy" do
    connect
    stub_method(Github::Api, :get, ->(*, **) { [ nil, nil ] }) { assert_equal :busy, lookup.status }
    stub_method(Github::Api, :get, ->(*, **) { [ 502, "{}" ] }) { assert_equal :busy, lookup.status }
    stub_method(Github::Api, :get, ->(*, **) { [ 200, "nope" ] }) { assert_equal :busy, lookup.status }
    stub_method(Github::Api, :get, ->(*, **) { raise "boom" }) { assert_equal :busy, lookup.status }
  end

  test "public_repo: a rejected token needs a reconnect" do
    connection = connect
    stub_method(Github::Api, :get, ->(*, **) { [ 401, "{}" ] }) { assert_equal :no_connection, lookup.status }
    assert connection.reload.needs_reconnect?
    assert_equal :no_connection, lookup.status
  end

  test "public_repo: no connection, or a name no project could use, never reaches GitHub" do
    calls = 0
    stub_method(Github::Api, :get, ->(*, **) { calls += 1; [ 200, repo_body ] }) do
      assert_equal :no_connection, lookup.status
      connect
      assert_equal :not_found, lookup(name: "bad name/with space").status
      assert_equal :not_found, lookup(name: "../../user").status
    end
    assert_equal 0, calls
  end

  test "public_repo: a definite answer is kept for a minute, a busy one is asked again" do
    connect
    cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    calls = 0
    stub_method(Github::Api, :get, ->(*, **) { calls += 1; [ 200, repo_body ] }) { 2.times { lookup } }
    assert_equal 1, calls
    stub_method(Github::Api, :get, ->(*, **) { calls += 1; [ nil, nil ] }) { 2.times { lookup(name: "octo/dog") } }
    assert_equal 3, calls
  ensure
    Rails.cache = cache
  end

  test "canonical_name gives GitHub's own spelling for a 200 about the same repository, and keeps it a day" do
    with_memory_cache do
      calls = []
      http = ->(path, **) { calls << path; [ 200, JSON.generate(full_name: "Octo/Cat") ] }
      assert_equal "Octo/Cat", Github::Repos.canonical_name("octo/cat", http: http)
      assert_equal "Octo/Cat", Github::Repos.canonical_name("https://github.com/octo/cat", http: ->(*, **) { flunk "cache hit expected" })
      assert_equal [ "/repos/octo/cat" ], calls
    end
  end

  test "canonical_name is nil for another repository, a 404, a 301, a rate limit, a bad body, junk and a network failure, and never keeps a nil" do
    with_memory_cache do
      [ [ 200, JSON.generate(full_name: "Octo/Dog") ], [ 404, "{}" ], [ 301, "{}" ], [ nil, nil ], [ 200, "nope" ], [ 200, "{}" ] ].each do |answer|
        assert_nil Github::Repos.canonical_name("octo/cat", http: ->(*, **) { answer }), answer.inspect
      end
      assert_nil Github::Repos.canonical_name("octo/cat", http: ->(*, **) { raise "boom" })
      assert_nil Github::Repos.canonical_name("not a repo", http: ->(*, **) { flunk "no call for junk" })
      assert_nil Github::Repos.canonical_name("octo/cat/tree", http: ->(*, **) { flunk "no call for junk" })
      assert_equal "Octo/Cat", Github::Repos.canonical_name("octo/cat", http: ->(*, **) { [ 200, JSON.generate(full_name: "Octo/Cat") ] }), "a nil was not kept"
    end
  end

  def with_memory_cache
    was = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    yield
  ensure
    Rails.cache = was
  end
end
