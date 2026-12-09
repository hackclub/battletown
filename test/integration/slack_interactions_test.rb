require "test_helper"
require_relative "../support/notifications_helper"

class SlackInteractionsRequestTest < ActionDispatch::IntegrationTest
  include NotificationsHelper
  include ActiveJob::TestHelper

  SECRET = "test-signing-secret-0123456789".freeze

  setup { @saved = SlackInteractions.snapshot }
  teardown { SlackInteractions.restore(@saved) }

  def block_actions(actions = [ { "action_id" => "dm:nudge:snooze", "value" => '{"dm_send":"tok"}' } ])
    { "type" => "block_actions", "user" => { "id" => "UCLICK1" }, "channel" => { "id" => "D123" }, "message" => { "ts" => "1.2" },
      "response_url" => "https://hooks.slack.com/actions/T/1/2", "actions" => actions }
  end

  def form(payload) = "payload=#{CGI.escape(JSON.generate(payload))}"

  def sign(body, timestamp: Time.now.to_i, secret: SECRET)
    { "X-Slack-Request-Timestamp" => timestamp.to_s,
      "X-Slack-Signature" => "v0=#{OpenSSL::HMAC.hexdigest('SHA256', secret, "v0:#{timestamp}:#{body}")}",
      "CONTENT_TYPE" => "application/x-www-form-urlencoded" }
  end

  def deliver(body, headers = sign(body))
    with_env("SLACK_SIGNING_SECRET" => SECRET) { post "/slack/interactions", params: body, headers: headers }
  end

  test "a valid signature queues the handler and answers 200 with no body" do
    seen = []
    SlackInteractions.register("dm", ->(action) { seen << action })
    body = form(block_actions)

    assert_enqueued_jobs 1, only: SlackInteractionJob do
      deliver(body)
    end
    assert_response :ok
    assert_empty response.body

    perform_enqueued_jobs
    action = seen.sole
    assert_equal "UCLICK1", action.slack_user_id
    assert_equal "dm:nudge:snooze", action.action_id
    assert_equal({ "dm_send" => "tok" }, action.value)
    assert_equal "https://hooks.slack.com/actions/T/1/2", action.response_url
    assert_equal "D123", action.channel
    assert_equal "1.2", action.message_ts
  end

  test "a wrong signature is 401 and nothing is queued" do
    body = form(block_actions)
    assert_no_enqueued_jobs { deliver(body, sign(body, secret: "another-secret")) }
    assert_response :unauthorized
  end

  test "a tampered body is 401" do
    body = form(block_actions)
    headers = sign(body)
    assert_no_enqueued_jobs { deliver(form(block_actions([ { "action_id" => "dm:evil", "value" => "x" } ])), headers) }
    assert_response :unauthorized
  end

  test "a stale timestamp is 401 even with a correct signature, and a future one too" do
    body = form(block_actions)
    deliver(body, sign(body, timestamp: 6.minutes.ago.to_i))
    assert_response :unauthorized
    deliver(body, sign(body, timestamp: 6.minutes.from_now.to_i))
    assert_response :unauthorized
    deliver(body, sign(body, timestamp: 4.minutes.ago.to_i))
    assert_response :ok
  end

  test "missing signature headers are 401" do
    body = form(block_actions)
    deliver(body, { "CONTENT_TYPE" => "application/x-www-form-urlencoded" })
    assert_response :unauthorized
  end

  test "with no signing secret configured it answers 503 and logs it" do
    body = form(block_actions)
    logs = capture_logs do
      with_env("SLACK_SIGNING_SECRET" => nil) { post "/slack/interactions", params: body, headers: sign(body) }
    end
    assert_response :service_unavailable
    assert_includes logs, "signing_secret_missing"
    assert_not_includes logs, SECRET
  end

  test "a blank signing secret counts as missing" do
    body = form(block_actions)
    with_env("SLACK_SIGNING_SECRET" => "") { post "/slack/interactions", params: body, headers: sign(body, secret: "") }
    assert_response :service_unavailable
  end

  test "a signed payload that is not block_actions is acknowledged and ignored" do
    body = form({ "type" => "view_submission", "user" => { "id" => "UCLICK1" } })
    assert_no_enqueued_jobs { deliver(body) }
    assert_response :ok
  end

  test "a signed body with no readable payload is 400" do
    body = "payload=%7Bnot-json"
    deliver(body)
    assert_response :bad_request
    deliver("other=1")
    assert_response :bad_request
  end

  test "an unknown action is acknowledged and logged, not an error" do
    body = form(block_actions([ { "action_id" => "mystery:thing", "value" => "x" } ]))
    logs = capture_logs do
      deliver(body)
      perform_enqueued_jobs
    end
    assert_response :ok
    assert_includes logs, "unknown_action prefix=mystery"
  end

  test "several buttons in one payload each run their own handler" do
    seen = []
    SlackInteractions.register("a", ->(action) { seen << action.action_id })
    SlackInteractions.register("b", ->(action) { seen << action.action_id })
    deliver(form(block_actions([ { "action_id" => "a:1", "value" => "x" }, { "action_id" => "b:2", "value" => "y" } ])))
    perform_enqueued_jobs
    assert_equal [ "a:1", "b:2" ], seen
  end

  test "a handler for someone else's button does nothing when the clicker does not match" do
    acted = []
    SlackInteractions.register("dm", lambda { |action|
      SlackInteractions.require_clicker!(action, "UOWNER")
      acted << action
    })
    deliver(form(block_actions))
    perform_enqueued_jobs
    assert_empty acted
  end

  test "the route is a POST only and needs no session or CSRF token" do
    get "/slack/interactions"
    assert_response :not_found
  end

  test "the payload parameter is filtered from the log" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    assert_equal "[FILTERED]", filter.filter("payload" => "{\"user\":{\"id\":\"UCLICK1\"}}")["payload"]
  end
end
