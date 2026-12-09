require "test_helper"
require_relative "../../support/ships_test_support"

# The review page's automatic checks: repository visibility and commits (GitHub's answers injected, never the network), coded time between commits,
# and the originality signals.
class Ships::RepoActivityTest < ActiveSupport::TestCase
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
    assert_equal "clear", Ships::Originality.call(@ship, info: { fork: false }, lookup: ->(_) { [] })[:status]

    fork = Ships::Originality.call(@ship, info: { fork: true, parent: "octo/original" }, lookup: ->(_) { [] })
    assert_equal "flagged", fork[:status]
    assert_match(/fork of octo\/original/, fork[:flags].first)
    assert_equal "flagged", Ships::Originality.call(@ship, info: { from_template: "octo/starter" }, lookup: ->(_) { [] })[:status]

    other = users(:new_user)
    Ship.create!(user: other, project: make_project(other, name: "Copy", hackatime: "copy"), status: "approved", description: "d", repo_url: REPO, coded_seconds: 3600, approved_seconds: 3600,
                 window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 3600 }, submitted_at: 1.day.ago,
                 reviewed_at: 1.day.ago, reviewer: @user)
    assert_match(/same code URL/, Ships::Originality.call(@ship, info: { fork: false }, lookup: ->(_) { [] })[:flags].first)
  end

  test "an unavailable Unified lookup is said, not guessed" do
    result = Ships::Originality.call(@ship, info: { fork: false }, lookup: ->(_) { nil })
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
end
