require "test_helper"
require_relative "../../support/ships_test_support"

# Whose repository it is: the owner in the link against the player's GitHub login, and the player's commits against everyone else's (GitHub injected, never the network).
class Ships::RepoOwnershipTest < ActiveSupport::TestCase
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @ship = Ship.create!(user: @user, project: make_project(@user), status: "submitted", description: "d", repo_url: "https://github.com/hackclub/sprig", coded_seconds: 7200,
                         window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 7200 }, submitted_at: Time.current)
    Rails.cache.clear
    @activity = { repo: "public", source: "github", all_authors: false, from: Time.utc(2026, 11, 9).to_f, to: Time.utc(2026, 11, 10).to_f, commits: [ { sha: "a" }, { sha: "b" } ] }
  end

  def github(commits: 5, contributors: [ { "login" => "someoneelse", "contributions" => 400 }, { "login" => "casey", "contributions" => 3 } ])
    lambda do |path, **|
      if path.include?("/contributors") then [ 200, contributors.to_json ]
      elsif path.include?("/commits") then [ 200, Array.new(commits) { { "sha" => "x" } }.to_json ]
      else [ 404, "" ]
      end
    end
  end

  def run_it(login: "casey", http: github)
    Rails.cache.clear
    GithubConnection.where(user_id: @user.id).delete_all
    GithubConnection.new(user: @user, login: login, github_uid: "4242", access_token: "t", connected_at: Time.current).save!(validate: false) if login
    Ships::RepoOwnership.call(@ship.reload, @activity, http: http)
  end

  test "a repository someone else owns says so, with the player's commits against the others'" do
    answer = run_it
    assert_equal "hackclub", answer[:repo_owner]
    assert_equal "casey", answer[:player_login]
    assert_equal false, answer[:owner_is_player]
    assert_equal({ player_commits: 2, all_commits: 5, other_commits: 3 }, answer[:window])
    assert_equal 3, answer[:overall][:player_commits]
    assert_equal 403, answer[:overall][:total_commits]
    assert_equal 400, answer[:overall][:other_commits]
    assert_match(/belongs to hackclub, not to the player/, answer[:notes].join)
  end

  test "the player's own repository is the player's, whatever the case" do
    @ship.update_columns(repo_url: "https://github.com/casey/cows")
    assert_equal true, run_it(login: "Casey")[:owner_is_player]
  end

  test "no linked GitHub account leaves ownership unanswered and says so" do
    answer = run_it(login: nil)
    assert_nil answer[:owner_is_player]
    assert_nil answer.dig(:window, :player_commits)
    assert_match(/not linked a GitHub account/, answer[:notes].join)
  end

  test "another host is not checked, and a silent GitHub is said" do
    @ship.update_columns(repo_url: "https://gitlab.com/a/b")
    assert_match(/not on GitHub/, run_it[:notes].first)
    @ship.update_columns(repo_url: "https://github.com/hackclub/sprig")
    answer = run_it(http: ->(*_, **) { [ nil, nil ] })
    assert_nil answer[:window]
    assert_nil answer[:overall]
    assert_match(/would not list/, answer[:notes].join)
  end
end
