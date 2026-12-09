require "test_helper"
require_relative "../../support/ships_test_support"

# The README shown inline on the review page: GitHub's rendering (injected here, never the network), cut down to safe HTML.
class Ships::ReadmeTest < ActiveSupport::TestCase
  include ShipsTestSupport

  setup do
    user = users(:onboarded)
    @ship = Ship.create!(user: user, project: make_project(user), status: "submitted", description: "d", repo_url: REPO, coded_seconds: 7200, window_start_date: Date.new(2026, 11, 9),
                         window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 7200 }, submitted_at: Time.current)
    Rails.cache.clear
  end

  def read(code, body) = Ships::Readme.call(@ship, http: ->(_path, accept:) { [ code, body ] })

  test "scripts, handlers, styles and javascript links are dropped; links open in a new tab; relative pictures point at the repository" do
    html = read(200, '<h1>Cows</h1><script>alert(1)</script><p onclick="x()">Run <a href="javascript:alert(1)">it</a> <a href="docs/run.md">docs</a> <a href="https://example.com">site</a></p>' \
                     '<img src="shots/a.png" onerror="x()"><iframe src="https://evil.example"></iframe><style>p{}</style>')[:html]
    assert_includes html, "<h1>Cows</h1>"
    assert_no_match(/script|onclick|onerror|iframe|<style|javascript:/i, html)
    assert_includes html, 'href="https://github.com/'
    assert_includes html, "/blob/HEAD/docs/run.md"
    assert_includes html, 'target="_blank"'
    assert_includes html, 'rel="noopener noreferrer"'
    assert_includes html, "https://raw.githubusercontent.com/"
    assert_includes html, "/HEAD/shots/a.png"
  end

  test "no README is missing, and an answer GitHub would not give is unknown" do
    assert_equal({ status: "missing" }, read(404, ""))
    Rails.cache.clear
    assert_equal({ status: "unknown" }, read(500, ""))
    Rails.cache.clear
    assert_equal({ status: "unknown" }, Ships::Readme.call(@ship, http: ->(_path, accept:) { [ nil, nil ] }))
  end

  test "a failed fetch is not cached, so the next open tries GitHub again" do
    Ships::Readme.call(@ship, http: ->(_path, accept:) { [ nil, nil ] })
    assert_equal "ok", read(200, "<p>hi</p>")[:status]
  end

  test "a repository that is not on GitHub is unsupported" do
    @ship.update_columns(repo_url: "https://gitlab.com/someone/thing")
    assert_equal({ status: "unsupported" }, read(200, "<p>x</p>"))
  end

  test "a body that arrives as raw bytes keeps its emoji and accents" do
    assert_includes read(200, "<p>caf\u00e9 \u{1F4BB}</p>".b)[:html], "caf\u00e9 \u{1F4BB}"
  end
end
