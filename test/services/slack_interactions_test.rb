require "test_helper"
require_relative "../support/notifications_helper"

class SlackInteractionsTest < ActiveSupport::TestCase
  include NotificationsHelper

  setup { @saved = SlackInteractions.snapshot }
  teardown { SlackInteractions.restore(@saved) }

  def payload(actions: [ { "action_id" => "dm:nudge:snooze", "value" => '{"dm_send":"tok123","minutes":30}' } ], **extra)
    { "type" => "block_actions", "user" => { "id" => "UCLICK1" }, "channel" => { "id" => "D123" }, "message" => { "ts" => "1700000000.000100" },
      "response_url" => "https://hooks.slack.com/actions/T1/2/3", "actions" => actions }.merge(extra)
  end

  test "an action carries the clicker, id, parsed value, response url, channel and message ts" do
    action = SlackInteractions.actions_from(payload).sole
    assert_equal "UCLICK1", action.slack_user_id
    assert_equal "dm:nudge:snooze", action.action_id
    assert_equal "dm", action.prefix
    assert_equal({ "dm_send" => "tok123", "minutes" => 30 }, action.value)
    assert_equal "https://hooks.slack.com/actions/T1/2/3", action.response_url
    assert_equal "D123", action.channel
    assert_equal "1700000000.000100", action.message_ts
  end

  test "a plain string value stays a string, a select reads selected_option and a bad action_id is skipped" do
    actions = SlackInteractions.actions_from(payload(actions: [
      { "action_id" => "dm:a", "value" => "yes" },
      { "action_id" => "dm:b", "selected_option" => { "value" => "{\"x\":1}" } },
      { "action_id" => "bad id with spaces", "value" => "no" },
      { "value" => "no action id" },
      "not a hash"
    ]))
    assert_equal [ "dm:a", "dm:b" ], actions.map(&:action_id)
    assert_equal "yes", actions.first.value
    assert_equal({ "x" => 1 }, actions.last.value)
  end

  test "a response_url that is not Slack's is dropped" do
    assert_nil SlackInteractions.actions_from(payload("response_url" => "https://evil.example/hook")).sole.response_url
  end

  test "the job hash round-trips" do
    action = SlackInteractions.actions_from(payload).sole
    assert_equal action, SlackInteractions::Action.from_job_hash(action.to_job_hash)
  end

  test "register validates its arguments and finds a handler by prefix" do
    handler = ->(_action) { }
    SlackInteractions.register("dm", handler)
    assert_same handler, SlackInteractions.handler_for("dm:anything:here")
    assert_nil SlackInteractions.handler_for("other:thing")
    assert_raises(ArgumentError) { SlackInteractions.register("a:b", handler) }
    assert_raises(ArgumentError) { SlackInteractions.register("", handler) }
    assert_raises(ArgumentError) { SlackInteractions.register("x", Object.new) }
  end

  test "clicker check accepts the same Slack id and rejects another, blank or missing one" do
    action = SlackInteractions.actions_from(payload).sole
    assert action.clicked_by?("UCLICK1")
    assert_not action.clicked_by?("UOTHER2")
    assert_not action.clicked_by?("")
    assert_not action.clicked_by?(nil)
    assert SlackInteractions.require_clicker!(action, "UCLICK1")
    assert_raises(SlackInteractions::WrongClicker) { SlackInteractions.require_clicker!(action, "UOTHER2") }
    nobody = SlackInteractions.actions_from(payload("user" => {})).sole
    assert_not nobody.clicked_by?("UCLICK1")
    assert_not nobody.clicked_by?(nil)
  end

  test "the clicker is looked up by their own Slack id" do
    user = create_user("clk1", slack_id: "UCLICK1")
    assert_equal user, SlackInteractions.actions_from(payload).sole.user
    assert_nil SlackInteractions.actions_from(payload("user" => { "id" => "UNOBODY" })).sole.user
  end

  test "the job runs the registered handler, ignores an unknown action and drops a wrong clicker or a crash" do
    seen = []
    SlackInteractions.register("dm", ->(action) { seen << action })
    SlackInteractions.register("boom", ->(_action) { raise "secret detail U999" })
    SlackInteractions.register("guard", ->(action) { SlackInteractions.require_clicker!(action, "UOWNER") })
    hash = ->(id, user = "UCLICK1") { SlackInteractions::Action.new(slack_user_id: user, action_id: id, value: nil, response_url: nil, channel: nil, message_ts: nil).to_job_hash }

    logs = capture_logs do
      SlackInteractionJob.perform_now(hash.call("dm:x"))
      SlackInteractionJob.perform_now(hash.call("nope:x"))
      SlackInteractionJob.perform_now(hash.call("boom:x"))
      SlackInteractionJob.perform_now(hash.call("guard:x"))
    end
    assert_equal [ "dm:x" ], seen.map(&:action_id)
    assert_includes logs, "unknown_action prefix=nope"
    assert_includes logs, "handler_failed prefix=boom error=RuntimeError"
    assert_includes logs, "wrong_clicker prefix=guard"
    assert_not_includes logs, "secret detail"
    assert_not_includes logs, "UCLICK1"
  end
end
