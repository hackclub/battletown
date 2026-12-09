require "test_helper"
require_relative "../../support/ships_test_support"

# The README as plain text for the admin MCP: GitHub's raw answer (injected here, never the network), cut to a length, and an error that says why, never a guess.
class Ships::ReadmeTextTest < ActiveSupport::TestCase
  include ShipsTestSupport

  setup do
    user = users(:onboarded)
    @ship = Ship.create!(user: user, project: make_project(user), status: "submitted", description: "d", repo_url: REPO, coded_seconds: 7200, window_start_date: Date.new(2026, 11, 9),
                         window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 7200 }, submitted_at: Time.current)
    Rails.cache.clear
  end

  def read(code, body, ship = @ship)
    Rails.cache.clear
    Ships::ReadmeText.call(ship, http: ->(_path, accept:) { [ code, body ] })
  end

  test "the text comes back as written, asked for raw" do
    asked = nil
    answer = Ships::ReadmeText.call(@ship, http: ->(path, accept:) { asked = [ path, accept ]; [ 200, "# Cows\n\nRun it." ] })
    assert_equal({ text: "# Cows\n\nRun it.", truncated: false, bytes: 15 }, answer)
    assert_match %r{\A/repos/.+/readme\z}, asked[0]
    assert_equal "application/vnd.github.raw+json", asked[1]
  end

  test "a long README is cut and says so" do
    answer = read(200, "a" * 25_000)
    assert_equal 20_000, answer[:text].length
    assert_equal true, answer[:truncated]
    assert_equal 25_000, answer[:bytes]
  end

  test "no README, GitHub silent and a repository elsewhere are errors that say why" do
    assert_match(/no README/, read(404, "")[:error])
    assert_match(/would not return/, read(500, "")[:error])
    assert_match(/no answer/, read(nil, nil)[:error])
    @ship.update_columns(repo_url: "https://gitlab.com/someone/cows")
    assert_match(/not on GitHub/, read(200, "x")[:error])
  end
end
