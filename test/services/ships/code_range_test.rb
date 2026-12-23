require "test_helper"
require_relative "../../support/ships_test_support"

# The commit range a ship added (GitHub injected, never the network): the base before the window, the head inside it, and the files between.
class Ships::CodeRangeTest < ActiveSupport::TestCase
  include ShipsTestSupport

  setup do
    user = users(:onboarded)
    @ship = Ship.create!(user: user, project: make_project(user), status: "submitted", description: "d", repo_url: "https://github.com/hackclub/sprig", coded_seconds: 7200,
                         window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 7200 }, submitted_at: Time.current)
    @activity = { repo: "public", from: Time.utc(2026, 11, 9).to_f, to: Time.utc(2026, 11, 10).to_f }
    Rails.cache.clear
  end

  def github(before: "base111", inside: "head222", compare: { "total_commits" => 3, "files" => [ { "filename" => "a.js", "status" => "added", "additions" => 10, "deletions" => 0 } ] })
    lambda do |path, **|
      if path.include?("/compare/") then compare ? [ 200, compare.to_json ] : [ 500, "" ]
      elsif path.include?("since=") then [ 200, (inside ? [ { "sha" => inside } ] : []).to_json ]
      elsif path.include?("/commits") then [ 200, (before ? [ { "sha" => before } ] : []).to_json ]
      end
    end
  end

  def run_it(http, activity = @activity)
    Rails.cache.clear
    Ships::CodeRange.call(@ship, activity, http: http)
  end

  test "the base is before the window, the head inside it, and the files between come with a compare link" do
    answer = run_it(github)
    assert_equal "base111", answer[:base_sha]
    assert_equal "head222", answer[:head_sha]
    assert_equal "https://github.com/hackclub/sprig/compare/base111...head222", answer[:compare_url]
    assert_equal [ { name: "a.js", status: "added", additions: 10, deletions: 0 } ], answer[:files]
    assert_equal 3, answer[:total_commits]
  end

  test "a first ship has no base, and a window with no commit has no head" do
    answer = run_it(github(before: nil))
    assert_nil answer[:base_sha]
    assert_match(/whole repository is new/, answer[:notes].join)
    assert_nil answer[:files]
    answer = run_it(github(inside: nil))
    assert_nil answer[:head_sha]
    assert_match(/nothing was added/, answer[:notes].join)
  end

  test "an unreadable comparison, a silent GitHub, a private repository and another host say so" do
    assert_match(/would not return the comparison/, run_it(github(compare: nil))[:notes].join)
    assert_match(/base is unknown/, run_it(->(*_, **) { [ nil, nil ] })[:notes].join)
    assert_match(/not public/, run_it(github, @activity.merge(repo: "private"))[:notes].join)
    @ship.update_columns(repo_url: "https://gitlab.com/a/b")
    assert_match(/not on GitHub/, run_it(github)[:notes].join)
  end
end
