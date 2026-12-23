require "test_helper"

# The ship form's automatic checks: GitHub's and the playable link's answers are injected, never the network.
class Ships::LinkChecksTest < ActiveSupport::TestCase
  REPO = "https://github.com/octo/cat".freeze
  DEMO = "https://octo.itch.io/cat".freeze

  def readme(text) = { encoding: "base64", content: Base64.strict_encode64(text) }.to_json

  def checks(github:, probe: ->(_) { :ok }, since: nil, demo: DEMO)
    Ships::LinkChecks.call(repo_url: REPO, demo_url: demo, since: since, github: github, probe: probe, cache: ActiveSupport::Cache::MemoryStore.new).index_by(&:key)
  end

  def happy
    lambda do |path|
      if path.include?("/commits") then [ 200, [ { sha: "a" } ].to_json ]
      elsif path.end_with?("/readme") then [ 200, readme("Play it at #{DEMO}") ]
      else [ 200, { private: false }.to_json ]
      end
    end
  end

  test "everything passes for a public repository whose README holds the playable link" do
    result = checks(github: happy)
    assert_equal %w[repo readme readme_link loads commits], result.keys
    assert(result.values.all? { |item| item.state == "ok" })
  end

  test "a private or missing repository fails and blocks, and nothing after it is claimed" do
    result = checks(github: ->(_) { [ 404, "{}" ] })
    assert_equal "fail", result["repo"].state
    assert result["repo"].blocker
    assert_equal "unchecked", result["readme"].state
  end

  test "a missing README fails and blocks; a README without the link only warns" do
    missing = checks(github: lambda { |path| path.end_with?("/readme") ? [ 404, "{}" ] : (path.include?("/commits") ? [ 200, "[{}]" ] : [ 200, { private: false }.to_json ]) })
    assert_equal "fail", missing["readme"].state
    assert missing["readme"].blocker
    other = checks(github: lambda { |path| path.end_with?("/readme") ? [ 200, readme("nothing here") ] : (path.include?("/commits") ? [ 200, "[{}]" ] : [ 200, { private: false }.to_json ]) })
    assert_equal "fail", other["readme_link"].state
    assert_not other["readme_link"].blocker
  end

  test "GitHub saying nothing (rate limit, timeout) is unchecked, never a failure" do
    result = checks(github: ->(_) { [ 403, "{}" ] })
    assert(%w[repo readme commits].all? { |key| result[key].state == "unchecked" })
    assert_equal "unchecked", checks(github: ->(_) { [ nil, nil ] })["repo"].state
  end

  test "a repository on another git host is never asked about GitHub: every repository check is unchecked and nothing blocks" do
    asked = []
    github = ->(path) { asked << path; [ 200, "{}" ] }
    items = Ships::LinkChecks.call(repo_url: "https://gitlab.com/octo/sub/cat", demo_url: DEMO, github: github, probe: ->(_) { :ok },
                                   cache: ActiveSupport::Cache::MemoryStore.new).index_by(&:key)

    assert_empty asked
    assert_equal "unchecked", items.fetch("repo").state
    assert_equal "unchecked", items.fetch("readme").state
    assert_equal "unchecked", items.fetch("readme_link").state
    assert_equal "unchecked", items.fetch("commits").state
    assert_equal "ok", items.fetch("loads").state
    assert_empty items.values.select { |item| item.state == "fail" }
  end

  test "no commits since the last ship fails softly" do
    result = checks(github: lambda { |path| path.include?("/commits") ? [ 200, "[]" ] : (path.end_with?("/readme") ? [ 200, readme(DEMO) ] : [ 200, { private: false }.to_json ]) }, since: 2.days.ago)
    assert_equal "fail", result["commits"].state
    assert_not result["commits"].blocker
    assert_match(/since your last ship/, result["commits"].label)
  end

  test "the playable link's answer comes from the probe and blocks when it fails" do
    result = checks(github: happy, probe: ->(_) { :fail })
    assert_equal "fail", result["loads"].state
    assert result["loads"].blocker
  end

  test "a link that is not https is not probed at all" do
    result = checks(github: happy, probe: ->(_) { flunk "probed" }, demo: "http://octo.itch.io/cat")
    assert_nil result["loads"]
  end

  test "only public addresses may be probed" do
    %w[127.0.0.1 10.1.2.3 192.168.0.5 172.16.0.1 169.254.169.254 0.0.0.0 ::1 fd00::1 100.64.0.1].each { |ip| assert_not Ships::LinkChecks.public_address?(ip), ip }
    assert Ships::LinkChecks.public_address?("93.184.216.34")
  end
end
