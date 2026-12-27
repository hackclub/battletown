require "test_helper"
require_relative "../../support/fraudy_helper"

# Fraudy::Client: the one place that talks to Fraudy. HTTP is injected (a callable returning [status, body]), never the network.
class Fraudy::ClientTest < ActiveSupport::TestCase
  include FraudyHelper

  GOOD = { hackatime_id: 4321, project: "space-farm", status: "scored", prediction: "suspicious", raw_score: 0.68, human_seconds: 36_000, ai_seconds: 10_800,
           recommended_deflation_seconds: 15_600, recommended_total_seconds: 31_200 }.freeze

  def ask(code, response, repo: "https://github.com/octo/space-farm")
    Fraudy::Client.check_fraud(hackatime_id: "4321", project: "space-farm", github_repo: repo, http: reply(code, response))
  end

  # A callable that records the request and answers with the canned response.
  def reply(code, response)
    lambda do |uri, headers:, body:|
      @sent = { uri: uri.to_s, headers: headers, body: JSON.parse(body) }
      [ code, response.is_a?(String) ? response : response.to_json ]
    end
  end

  test "a scored answer carries the tier and the four figures, and the request is the documented one" do
    result = ask(200, GOOD)
    assert_equal "scored", result.state
    assert_equal "suspicious", result.prediction
    assert_equal [ 36_000, 10_800, 15_600, 31_200 ], [ result.human_seconds, result.ai_seconds, result.recommended_deflation_seconds, result.recommended_total_seconds ]
    assert_not result.error?
    assert_equal "https://fraudy.hackclub.com/api/v1/check-fraud", @sent[:uri]
    assert_equal "Bearer #{FraudyHelper::TOKEN}", @sent[:headers]["Authorization"]
    assert_equal "application/json", @sent[:headers]["Content-Type"]
    assert_equal({ "hackatime_id" => 4321, "project" => "space-farm", "github_repo" => "https://github.com/octo/space-farm" }, @sent[:body], "the id goes as a number")
  end

  test "a GitHub link keeps the case it is given, and is tidied like any other" do
    {
      "https://github.com/Octo/Space-Farm" => "https://github.com/Octo/Space-Farm",
      "  HTTP://www.GitHub.com/Octo/Space-Farm.git/ " => "https://github.com/Octo/Space-Farm",
      "https://github.com/octo/space-farm" => "https://github.com/octo/space-farm",
      "https://github.com/Octo/Space-Farm/tree/main" => "https://github.com/Octo/Space-Farm/tree/main", # not a plain repo link: sent as is
      "https://GitLab.com/Octo/Sub/Cat.git" => "https://gitlab.com/Octo/Sub/Cat",
      "not a url" => "not a url"
    }.each do |given, sent|
      ask(200, GOOD, repo: given)
      assert_equal sent, @sent[:body]["github_repo"], given
    end
  end

  test "raw_score is ignored and an unknown or null prediction is no verdict" do
    assert_not_includes ask(200, GOOD).to_h.keys, :raw_score
    assert_nil ask(200, GOOD.merge(prediction: nil)).prediction
    assert_nil ask(200, GOOD.merge(prediction: "something new")).prediction
  end

  test "no heartbeats is its own state" do
    result = ask(200, { status: "no_heartbeats", prediction: nil, human_seconds: 0, ai_seconds: 0 })
    assert_equal "no_heartbeats", result.state
    assert_nil result.prediction
  end

  test "an answer with an unknown status is treated as Fraudy being unwell" do
    result = ask(200, { status: "weird" })
    assert_equal [ "error", "unavailable" ], [ result.state, result.code ]
  end

  test "each documented error keeps its code and reads in plain words, not Fraudy's API wording" do
    [ [ 400, "invalid_request" ], [ 400, "not_github" ], [ 400, "repo_mismatch" ], [ 401, "unauthorized" ], [ 403, "forbidden" ], [ 404, "not_found" ], [ 422, "too_much_history" ] ].each do |status, code|
      result = ask(status, { error: { code: code, message: "github_repo: Invalid input for #{code}" } })
      assert_equal [ "error", code, Fraudy::Client::PLAIN.fetch(code) ], [ result.state, result.code, result.message ]
      assert result.error?
    end
    assert_equal Fraudy::Client::PLAIN["not_found"], ask(404, { error: { code: "not_found" } }).message
  end

  test "an error code nobody documented shows Fraudy's own message, cut short, and with no code a code from the status" do
    assert_equal [ "new_rule", "Fraudy says new_rule" ], ask(409, { error: { code: "new_rule", message: "Fraudy says new_rule" } }).then { |result| [ result.code, result.message ] }
    long = ask(409, { error: { code: "new_rule", message: "x" * 900 } })
    assert_operator long.message.length, :<=, Fraudy::Client::MESSAGE_MAX
    result = ask(418, { oops: true })
    assert_equal "error_418", result.code
    assert_match(/418/, result.message)
  end

  test "a 503, a 500, a 429, a bad body and no answer all say Fraudy is busy or down" do
    [ [ 503, { error: { code: "busy", message: "internal detail" } } ], [ 500, "boom" ], [ 429, {} ], [ 200, "<html>nope</html>" ], [ 400, "not json" ], [ nil, nil ] ].each do |code, body|
      result = ask(code, body)
      assert_equal [ "error", "unavailable", Fraudy::Client::BUSY ], [ result.state, result.code, result.message ], "status #{code.inspect}"
    end
  end

  test "a timeout or any exception from the transport never escapes" do
    [ Net::ReadTimeout, Net::OpenTimeout, SocketError, OpenSSL::SSL::SSLError, RuntimeError ].each do |error|
      result = Fraudy::Client.check_fraud(hackatime_id: "4321", project: "p", github_repo: "", http: ->(*, **) { raise error })
      assert_equal "unavailable", result.code, error.name
    end
  end

  test "the repository is always sent: tidied but in its own case for a GitHub link, as given otherwise" do
    ask(200, GOOD, repo: "https://GitHub.com/Octo/Space-Farm.git")
    assert_equal "https://github.com/Octo/Space-Farm", @sent[:body]["github_repo"]
    ask(200, GOOD, repo: "https://gitlab.com/octo/space-farm")
    assert_equal "https://gitlab.com/octo/space-farm", @sent[:body]["github_repo"]
    assert_raises(ArgumentError) { Fraudy::Client.check_fraud(hackatime_id: "1", project: "p", http: ->(*, **) { [ 200, "{}" ] }) }
  end

  test "the token never appears in a result, even when Fraudy echoes it back" do
    echoed = ask(409, { error: { code: "new_rule", message: "bad token #{FraudyHelper::TOKEN}" } })
    assert_not_includes echoed.to_h.values.join(" "), FraudyHelper::TOKEN
    assert_not_includes ask(200, GOOD).to_cache.to_json, FraudyHelper::TOKEN
    assert_not_includes ask(503, {}).to_cache.to_json, FraudyHelper::TOKEN
  end

  test "FRAUDY_URL points the request elsewhere and configured? follows the token" do
    ENV["FRAUDY_URL"] = "http://127.0.0.1:9999/"
    ask(200, GOOD)
    assert_equal "http://127.0.0.1:9999/api/v1/check-fraud", @sent[:uri]
    assert Fraudy.configured?
    ENV["FRAUDY_TOKEN"] = "  "
    assert_not Fraudy.configured?
    ENV.delete("FRAUDY_TOKEN")
    assert_not Fraudy.configured?
  end

  test "the deep link encodes the exact project name" do
    assert_equal "https://fraudy.hackclub.com/?u=4321&project=My%20site%20%26%20more", Fraudy.url_for("4321", "My site & more")
  end

  test "the real transport uses the documented timeouts and returns [nil, nil] when nothing answers" do
    assert_equal({ open: 5, read: 240 }, Fraudy::Client::TIMEOUTS)
    ENV["FRAUDY_URL"] = "http://127.0.0.1:1"
    assert_equal [ nil, nil ], Fraudy::Client.post(URI("http://127.0.0.1:1/api/v1/check-fraud"), headers: {}, body: "{}")
  end
end
