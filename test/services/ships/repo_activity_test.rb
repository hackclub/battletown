require "test_helper"
require_relative "../../support/ships_test_support"

# The review page's automatic checks: repository visibility and commits (GitHub's answers injected, never the network), coded time between commits,
# and the originality signals.
class Ships::RepoActivityTest < ActiveSupport::TestCase
  CLEAR_VERDICT = UnifiedYsws::DoubleClaim::Verdict.new(status: :checked, claims: [], recent: 0, reason: nil)

  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @project = make_project(@user)
    @ship = Ship.create!(user: @user, project: @project, status: "submitted", description: "d", repo_url: REPO, coded_seconds: 7200, window_start_date: Date.new(2026, 11, 9),
                         window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 7200 }, submitted_at: Time.current)
    @from = ActiveSupport::TimeZone[@user.time_zone.to_s].then { |zone| (zone || ActiveSupport::TimeZone["UTC"]).local(2026, 11, 9).beginning_of_day.to_f }
    Rails.cache.clear
  end

  def repo_json(**extra) = { private: false, fork: false }.merge(extra).to_json

  def commit(sha, at, message) = { sha: sha * 7, commit: { message: "#{message}\n\nbody", committer: { date: Time.zone.at(at).utc.iso8601 } } }

  test "a public repository, its commits in order, and coded time attributed between them" do
    spans = [ [ @from + 3600, @from + 7200 ], [ @from + 10_800, @from + 12_600 ] ]
    http = lambda do |path|
      if path.end_with?("/commits") || path.include?("/commits?") then [ 200, [ commit("b", @from + 12_000, "second"), commit("a", @from + 7000, "first") ].to_json ]
      elsif path.end_with?("/readme") then [ 200, { size: 1200 }.to_json ]
      else [ 200, repo_json ]
      end
    end

    result = Ships::RepoActivity.call(@ship, http: http, spans_source: -> { spans })

    assert_equal "public", result[:repo]
    assert_equal %w[first second], result[:commits].map { |c| c[:message] }
    assert_equal [ 3400, 1400 ], result[:commits].map { |c| c[:seconds] }
    assert_equal 1200, result[:readme]
    assert_equal 600, result[:uncommitted] # the last span runs ten minutes past the last commit
    assert_equal "second", result[:commits].last[:message]
  end

  OLD_TIP = "50e0d331c600e690cb93ad7767c55ffc461043e1".freeze

  # GitHub as it answers after a player reset git: the branch holds only the newest commit, the activity API names the old tip, and that tip still has the earlier commits.
  def force_push_http(activity: nil, activity_calls: nil)
    lambda do |path|
      activity_calls&.push(path)
      if path.include?("/activity?") then activity || [ 200, [ { activity_type: "force_push", ref: "refs/heads/main", before: OLD_TIP, after: "3c083d1", timestamp: Time.zone.at(@from + 9000).utc.iso8601 } ].to_json ]
      elsif path.include?("/commits?") && path.include?("sha=#{OLD_TIP}") then [ 200, [ commit("c", @from + 4000, "third"), commit("a", @from + 1000, "first"), commit("b", @from + 2000, "second") ].to_json ]
      elsif path.include?("/commits?") then [ 200, [ commit("d", @from + 12_000, "after reset") ].to_json ]
      elsif path.end_with?("/readme") then [ 200, { size: 1 }.to_json ]
      else [ 200, repo_json(default_branch: "main") ]
      end
    end
  end

  test "a force push of the default branch brings the commits it overwrote back into the timeline, merged and in order" do
    calls = []
    result = Ships::RepoActivity.call(@ship, http: force_push_http(activity_calls: calls), spans_source: -> { })

    assert_equal [ "first", "second", "third", "after reset" ], result[:commits].map { |c| c[:message] }
    assert_equal [ { at: @from + 9000, restored: 3 } ], result[:force_pushes].map { |push| { at: push[:at], restored: push[:restored] } }
    assert_equal 1, calls.count { |path| path.include?("/activity?") }
    assert_includes calls.find { |path| path.include?("/activity?") }, "activity_type=force_push"
  end

  test "a commit both on the branch and behind the force push is listed once" do
    http = lambda do |path|
      if path.include?("/activity?") then [ 200, [ { before: OLD_TIP, timestamp: Time.zone.at(@from + 9000).utc.iso8601 } ].to_json ]
      elsif path.include?("/commits?") then [ 200, [ commit("a", @from + 1000, "first"), commit("b", @from + 2000, "second") ].to_json ]
      elsif path.end_with?("/readme") then [ 200, { size: 1 }.to_json ]
      else [ 200, repo_json(default_branch: "main") ]
      end
    end
    result = Ships::RepoActivity.call(@ship, http: http, spans_source: -> { })

    assert_equal %w[first second], result[:commits].map { |c| c[:message] }
    assert_empty result[:force_pushes]
  end

  test "no force push leaves the commit list as it was" do
    result = Ships::RepoActivity.call(@ship, http: force_push_http(activity: [ 200, "[]" ]), spans_source: -> { })

    assert_equal [ "after reset" ], result[:commits].map { |c| c[:message] }
    assert_empty result[:force_pushes]
  end

  test "a force push from before the window began is not followed" do
    old = [ { before: OLD_TIP, timestamp: Time.zone.at(@from - 86_400 * 3).utc.iso8601 } ].to_json
    result = Ships::RepoActivity.call(@ship, http: force_push_http(activity: [ 200, old ]), spans_source: -> { })

    assert_equal [ "after reset" ], result[:commits].map { |c| c[:message] }
  end

  test "an activity API that fails or answers nonsense leaves the commit list as it was" do
    [ [ nil, nil ], [ 403, "{}" ], [ 200, "not json" ], [ 200, "{}" ] ].each do |answer|
      Rails.cache.clear
      result = Ships::RepoActivity.call(@ship, http: force_push_http(activity: answer), spans_source: -> { })

      assert_equal "public", result[:repo]
      assert_equal [ "after reset" ], result[:commits].map { |c| c[:message] }
      assert_empty result[:force_pushes]
    end
  end

  test "at most five force pushes are followed" do
    pushes = (1..8).map { |i| { before: i.to_s * 40, timestamp: Time.zone.at(@from + i * 100).utc.iso8601 } }.to_json
    calls = []
    Ships::RepoActivity.call(@ship, http: force_push_http(activity: [ 200, pushes ], activity_calls: calls), spans_source: -> { })

    assert_equal 5, calls.count { |path| path.include?("/commits?") && path.include?("sha=") }
  end

  test "line counts come from each commit's own request, and coded time after the last commit is returned" do
    spans = [ [ @from + 3600, @from + 20_000 ] ]
    http = lambda do |path|
      if path.include?("/commits/") then [ 200, { stats: { additions: 130, deletions: 12 } }.to_json ]
      elsif path.include?("/commits?") then [ 200, [ commit("a", @from + 7000, "first") ].to_json ]
      elsif path.end_with?("/readme") then [ 200, { size: 1 }.to_json ]
      else [ 200, repo_json ]
      end
    end

    result = Ships::RepoActivity.call(@ship, http: http, spans_source: -> { spans })

    assert_equal [ 130, 12 ], result[:commits].first.values_at(:additions, :deletions)
    assert_equal "body", result[:commits].first[:body]
    assert_equal 13_000, result[:uncommitted]
  end

  test "a repository GitHub says does not exist is private, and an unreachable GitHub is unknown, never an answer" do
    assert_equal "private", Ships::RepoActivity.call(@ship, http: ->(_) { [ 404, "{}" ] }, spans_source: -> { })[:repo]
    Rails.cache.clear
    assert_equal "unknown", Ships::RepoActivity.call(@ship, http: ->(_) { [ nil, nil ] }, spans_source: -> { })[:repo]
    Rails.cache.clear
    assert_equal "unknown", Ships::RepoActivity.call(@ship, http: ->(_) { [ 403, "{}" ] }, spans_source: -> { })[:repo]
  end

  test "originality is clear for a plain repository and flagged for a fork, a template, or another player's ship on the same code" do
    assert_equal "clear", Ships::Originality.call(@ship, info: { fork: false }, lookup: ->(_) { CLEAR_VERDICT })[:status]

    fork = Ships::Originality.call(@ship, info: { fork: true, parent: "octo/original" }, lookup: ->(_) { CLEAR_VERDICT })
    assert_equal "flagged", fork[:status]
    assert_match(/fork of octo\/original/, fork[:flags].first)
    assert_equal "flagged", Ships::Originality.call(@ship, info: { from_template: "octo/starter" }, lookup: ->(_) { CLEAR_VERDICT })[:status]

    other = users(:new_user)
    Ship.create!(user: other, project: make_project(other, name: "Copy", hackatime: "copy"), status: "approved", description: "d", repo_url: REPO, coded_seconds: 3600, approved_seconds: 3600,
                 window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 3600 }, submitted_at: 1.day.ago,
                 reviewed_at: 1.day.ago, reviewer: @user)
    assert_match(/same code URL/, Ships::Originality.call(@ship, info: { fork: false }, lookup: ->(_) { CLEAR_VERDICT })[:flags].first)
  end

  test "an unavailable Unified lookup is said, not guessed" do
    result = Ships::Originality.call(@ship, info: { fork: false }, lookup: ->(_) { UnifiedYsws::DoubleClaim::Verdict.unchecked("no_token") })
    assert_equal "clear", result[:status]
    assert_includes result[:notes], "The Unified YSWS DB was not checked"
  end

  # --- the GitHub request itself (Net::HTTP replaced, nothing leaves the machine) ---

  FakeGithubResponse = Struct.new(:code, :body, :headers) do
    def [](name) = headers[name.to_s.downcase]
  end

  # Runs the block with Net::HTTP.start answering `response` to every request; returns the block's value and the requests that were made.
  def with_github_answering(response)
    sent = []
    connection = Object.new
    connection.define_singleton_method(:request) { |request| (sent << request) && response }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, **_options, &block| block.call(connection) }
    [ yield, sent ]
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end

  def fetch_with(response, token: nil)
    previous = ENV["GITHUB_TOKEN"]
    token ? ENV["GITHUB_TOKEN"] = token : ENV.delete("GITHUB_TOKEN")
    with_github_answering(response) { Ships::RepoActivity.fetch("/repos/a/b") }
  ensure
    previous ? ENV["GITHUB_TOKEN"] = previous : ENV.delete("GITHUB_TOKEN")
  end

  test "every GitHub request carries the token when GITHUB_TOKEN is set, and none when it is not" do
    ok = FakeGithubResponse.new("200", "{}", {})
    result, sent = fetch_with(ok, token: "secret-token-value")
    assert_equal [ 200, "{}" ], result
    assert_equal "Bearer secret-token-value", sent.first["Authorization"]

    _, sent = fetch_with(ok)
    assert_nil sent.first["Authorization"]
    _, sent = fetch_with(ok, token: "")
    assert_nil sent.first["Authorization"], "an empty token is no token"
  end

  test "a rate limited answer is unchecked like a timeout and never raises" do
    [ FakeGithubResponse.new("403", "{}", { "x-ratelimit-remaining" => "0" }), FakeGithubResponse.new("429", "{}", {}),
      FakeGithubResponse.new("403", "{}", { "retry-after" => "60" }) ].each do |response|
      assert_equal [ nil, nil ], fetch_with(response).first, response.code
    end
    assert_equal [ 403, "{}" ], fetch_with(FakeGithubResponse.new("403", "{}", { "x-ratelimit-remaining" => "12" })).first, "a plain 403 is still an answer"
  end

  test "the ship form checks come back unchecked, not failed, when GitHub says the allowance is used up" do
    limited = FakeGithubResponse.new("403", "{}", { "x-ratelimit-remaining" => "0" })
    items, = with_github_answering(limited) do
      Ships::LinkChecks.call(repo_url: REPO, demo_url: "", github: Ships::RepoActivity.method(:fetch), cache: ActiveSupport::Cache::MemoryStore.new)
    end
    assert_equal %w[repo readme commits], items.map(&:key)
    assert_equal [ "unchecked" ], items.map(&:state).uniq
  end

  test "a link to another git host draws the player's I've committed presses as commits, without asking GitHub" do
    @ship.update!(repo_url: "https://gitlab.com/octo/space-farm")
    other_project = make_project(@user, name: "Other", hackatime: "other")
    first = CommitSkip.create!(user: @user, project: @project, kind: "committed", created_at: Time.zone.at(@from + 7200))
    second = CommitSkip.create!(user: @user, project: @project, kind: "committed", created_at: Time.zone.at(@from + 12_600))
    CommitSkip.create!(user: @user, project: @project, kind: "skip", created_at: Time.zone.at(@from + 9000))
    CommitSkip.create!(user: @user, project: @project, kind: "committed", created_at: Time.zone.at(@from - 3600))
    CommitSkip.create!(user: @user, project: @project, kind: "committed", created_at: Time.zone.at(@from + 90_000))
    CommitSkip.create!(user: @user, project: other_project, kind: "committed", created_at: Time.zone.at(@from + 8000))
    spans = [ [ @from + 3600, @from + 7200 ], [ @from + 10_800, @from + 13_200 ] ]
    seen = []

    result = Ships::RepoActivity.call(@ship, http: ->(path) { seen << path; [ 200, "{}" ] }, spans_source: -> { spans })

    assert_empty seen
    assert_equal "other", result[:repo]
    assert_equal "self_reported", result[:source]
    assert_equal [ first.created_at.to_f, second.created_at.to_f ], result[:commits].map { |c| c[:at] }
    assert_equal [ "Marked as committed" ] * 2, result[:commits].map { |c| c[:message] }
    assert_equal [ 3600, 1800 ], result[:commits].map { |c| c[:seconds] }
    assert_nil result[:commits].first[:sha]
    assert_equal 600, result[:uncommitted]
  end

  test "a link to another git host with no presses has no commits" do
    @ship.update!(repo_url: "https://gitlab.com/octo/space-farm")
    result = Ships::RepoActivity.call(@ship, http: ->(_) { [ 200, "{}" ] }, spans_source: -> { nil })
    assert_equal [], result[:commits]
    assert_equal "other", result[:repo]
  end

  test "a GitHub ship's activity is marked as from GitHub" do
    assert_equal "github", Ships::RepoActivity.call(@ship, http: ->(_) { [ 404, "" ] }, spans_source: -> { nil })[:source]
  end

  def author_commit(sha, at, login) = commit(sha, at, "by #{login}").merge(author: { login: login })

  def shared_repo_http(rows, seen = [])
    lambda do |path|
      seen << path
      if path.include?("/commits?") then [ 200, rows.to_json ]
      elsif path.end_with?("/readme") then [ 200, { size: 1 }.to_json ]
      else [ 200, repo_json ]
      end
    end
  end

  test "in a repository shared with others only the connected player's own commits are drawn" do
    GithubConnection.create!(user: @user, github_uid: "77", login: "Octo", access_token: "t", scopes: "read:user", connected_at: Time.current)
    seen = []
    rows = [ author_commit("a", @from + 3600, "octo"), author_commit("b", @from + 5000, "teammate"), author_commit("c", @from + 7000, "OCTO") ]

    result = Ships::RepoActivity.call(@ship, http: shared_repo_http(rows, seen), spans_source: -> { nil })

    assert_equal [ "by octo", "by OCTO" ], result[:commits].map { |c| c[:message] }
    assert_includes seen.find { |path| path.include?("/commits?") }, "author=Octo"
    assert_equal false, result[:all_authors]
  end

  test "a player with no GitHub connection shows every commit and says so" do
    rows = [ author_commit("a", @from + 3600, "octo"), author_commit("b", @from + 5000, "teammate") ]

    result = Ships::RepoActivity.call(@ship, http: shared_repo_http(rows), spans_source: -> { nil })

    assert_equal 2, result[:commits].size
    assert_equal true, result[:all_authors]
  end

  def filtering_http(rows, seen = [])
    lambda do |path|
      seen << path
      if path.include?("/commits?") then [ 200, (path.include?("author=") ? [] : rows).to_json ]
      elsif path.end_with?("/readme") then [ 200, { size: 1 }.to_json ]
      else [ 200, repo_json ]
      end
    end
  end

  test "a connected player with no commits of their own while the repository has some is told why (an email GitHub can't match)" do
    GithubConnection.create!(user: @user, github_uid: "77", login: "octo", access_token: "t", scopes: "read:user", connected_at: Time.current)
    rows = [ author_commit("a", @from + 3600, "teammate") ]

    result = Ships::RepoActivity.call(@ship, http: filtering_http(rows), spans_source: -> { nil })

    assert_empty result[:commits]
    assert_equal true, result[:others_commits]
  end

  test "a connected player in a repository with no commits at all is plainly no commits" do
    GithubConnection.create!(user: @user, github_uid: "77", login: "octo", access_token: "t", scopes: "read:user", connected_at: Time.current)

    result = Ships::RepoActivity.call(@ship, http: filtering_http([]), spans_source: -> { nil })

    assert_empty result[:commits]
    assert_equal false, result[:others_commits]
  end

  test "a player who chose I don't use GitHub is drawn from their I've committed presses even when the link is on github.com" do
    @user.update_columns(github_opt_out_at: Time.current)
    press = CommitSkip.create!(user: @user, project: @project, kind: "committed")
    press.update_columns(created_at: Time.zone.at(@from + 5000))
    seen = []
    rows = [ author_commit("a", @from + 3600, "someone"), author_commit("b", @from + 4000, "someone-else") ]

    result = Ships::RepoActivity.call(@ship, http: shared_repo_http(rows, seen), spans_source: -> { nil })

    assert_equal "self_reported", result[:source]
    assert_equal "public", result[:repo]
    assert_equal [ "Marked as committed" ], result[:commits].map { |c| c[:message] }
    assert_equal false, result[:all_authors]
    assert_nil seen.find { |path| path.include?("/commits?") }, "other people's commits are never asked for"
  end
end
