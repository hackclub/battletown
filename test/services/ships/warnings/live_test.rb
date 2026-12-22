require "test_helper"
require_relative "../../../support/ships_test_support"
require_relative "../../../support/preship_warnings_support"

# The warnings as the screens use them: remembered, never asked on every render, and the two that block only on a definite answer.
class Ships::Warnings::LiveTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include PreshipWarningsSupport
  include ActiveJob::TestHelper

  Live = Ships::Warnings::Live

  setup do
    use_memory_cache
    @user = users(:onboarded)
    @project = make_project(@user)
    @project.update_columns(repo_url: REPO_URL)
    3.times { |day| code(@user, Date.new(2026, 12, 7 + day), 3600) }
    travel_to Time.utc(2026, 12, 10, 12)
  end

  teardown { reset_preship }

  test "a clean answer is remembered, so a second render asks nobody" do
    calls = []
    Live.http = fake_github(calls: calls)
    first = Live.call(@project, only: %w[repo_no_project_files readme_content])
    assert_predicate first["repo_no_project_files"], :ok?
    asked = calls.size
    assert_operator asked, :>, 0
    second = Live.call(@project, only: %w[repo_no_project_files readme_content])
    assert_equal asked, calls.size
    assert_equal first, second
  end

  test "a warning is remembered for two minutes, a clean answer for ten, an unchecked one for one" do
    Live.http = fake_github(files: %w[game.zip])
    assert_predicate Live.call(@project, only: "repo_no_project_files")["repo_no_project_files"], :warn?
    Live.http = fake_github(files: %w[main.py])
    assert_predicate Live.call(@project, only: "repo_no_project_files")["repo_no_project_files"], :warn?, "still remembered"
    travel 3.minutes
    assert_predicate Live.call(@project, only: "repo_no_project_files")["repo_no_project_files"], :ok?, "asked again after two minutes"
    Live.http = down_github
    assert_predicate Live.call(@project, only: "repo_no_project_files")["repo_no_project_files"], :ok?, "a clean answer holds"
    travel 11.minutes
    assert_predicate Live.call(@project, only: "repo_no_project_files")["repo_no_project_files"], :unchecked?
    Live.http = fake_github(files: %w[main.py])
    assert_predicate Live.call(@project, only: "repo_no_project_files")["repo_no_project_files"], :unchecked?, "an unchecked answer is remembered for a minute"
    travel 61.seconds
    assert_predicate Live.call(@project, only: "repo_no_project_files")["repo_no_project_files"], :ok?
  end

  test "what the answer depends on is part of what it is remembered by: a new repository link asks again" do
    Live.http = fake_github(files: %w[game.zip])
    assert_predicate Live.call(@project, only: "repo_no_project_files")["repo_no_project_files"], :warn?
    Live.http = fake_github(files: %w[main.py])
    assert_predicate Live.call(@project, only: "repo_no_project_files", repo_url: "https://github.com/octo/other")["repo_no_project_files"], :ok?
  end

  test "wait: false never asks anyone: it returns unchecked, and a background job asks once a minute" do
    calls = []
    Live.http = fake_github(calls: calls)
    assert_enqueued_jobs 1, only: Ships::WarmWarningsJob do
      result = Live.call(@project, only: %w[commit_cadence], wait: false)
      assert_predicate result["commit_cadence"], :unchecked?
      Live.call(@project, only: %w[commit_cadence], wait: false)
    end
    assert_empty calls
    perform_enqueued_jobs(only: Ships::WarmWarningsJob) # the flag is off, so the job does nothing
    assert_predicate Live.call(@project, only: %w[commit_cadence], wait: false)["commit_cadence"], :unchecked?
    Rails.cache.delete("preship/warming/#{@project.id}")
    Live.call(@project, only: %w[commit_cadence], wait: false)
    with_feature(:preship_warnings) { perform_enqueued_jobs(only: Ships::WarmWarningsJob) }
    assert_predicate Live.call(@project, only: %w[commit_cadence], wait: false)["commit_cadence"], :warn?
  end

  test "an answer that fails, or a project with nothing coded, is unchecked, never an error" do
    Live.http = ->(_path) { raise "boom" }
    assert_predicate Live.call(@project, only: "repo_no_project_files")["repo_no_project_files"], :unchecked?
    empty = make_project(@user, name: "Empty", hackatime: "empty-one")
    assert_predicate Live.call(empty, only: "readme_content")["readme_content"], :unchecked?
  end

  test "refusals: no project files blocks, files do not, GitHub down does not" do
    Live.http = fake_github(files: %w[game.zip])
    assert_equal %w[repo_no_project_files], Live.refusals(@project).map(&:key)
    Live.http = fake_github(files: %w[main.py])
    assert_empty Live.refusals(@project), "a fresh ask, not the remembered warning"
    Live.http = down_github
    assert_empty Live.refusals(@project)
  end

  test "refusals read the links the form is sending, not the saved ones" do
    Live.http = ->(path) { path.include?("/repos/octo/zipped") ? fake_github(files: %w[a.zip]).call(path) : fake_github.call(path) }
    assert_empty Live.refusals(@project)
    assert_equal %w[repo_no_project_files], Live.refusals(@project, repo_url: "https://github.com/octo/zipped").map(&:key)
  end

  test "double dipping blocks on a record from another program that could include this window, not on one that could not" do
    Live.http = fake_github
    Live.double_claim = -> { verdict(possible: true) }
    assert_equal %w[double_dip], Live.refusals(@project).map(&:key)
    Live.double_claim = -> { verdict(possible: false) }
    assert_empty Live.refusals(@project)
    Live.double_claim = -> { UnifiedYsws::DoubleClaim::Verdict.unchecked("no_token") }
    assert_empty Live.refusals(@project)
  end

  test "Cupid blocks only while its ship is listed there now; approved hours on a game no longer listed warn but never block" do
    Live.http = fake_github
    Live.double_claim = -> { UnifiedYsws::DoubleClaim::Verdict.new(status: :checked, claims: [], recent: 0, reason: nil) }
    Live.cupid = -> { { "game" => { "listed" => true, "ships" => 0, "approvedHours" => 0 } } }
    assert_equal %w[double_dip], Live.refusals(@project).map(&:key)
    Live.cupid = -> { { "game" => { "listed" => false, "ships" => 1, "approvedHours" => 2.5 } } }
    warned = Live.call(@project, only: "double_dip", fresh: true)["double_dip"]
    assert_predicate warned, :warn?
    assert_not Live.blocking?(warned)
    assert_empty Live.refusals(@project)
    Live.cupid = -> { nil }
    assert_empty Live.refusals(@project)
  end

  test "the AI badge starts at 25% of the window, below the detector's 30% warning" do
    result = ->(share, status) { Ships::Warnings::Result.new(key: "ai_share", status: status, facts: { hackatime_share: share }) }
    assert Live.ai_badge?(result.(0.28, :ok))
    assert Live.ai_badge?(result.(0.25, :ok))
    assert_not Live.ai_badge?(result.(0.24, :ok))
    assert Live.ai_badge?(result.(nil, :warn).then { |r| Ships::Warnings::Result.new(key: "ai_share", status: :warn, facts: { reason: "commit_messages" }) })
    assert_not Live.ai_badge?(Ships::Warnings::Result.new(key: "ai_share", status: :unchecked, facts: {}))
  end
end
