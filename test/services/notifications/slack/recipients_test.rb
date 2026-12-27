require "test_helper"
require_relative "../../../support/notifications_helper"

# The real adapter outside production only messages the staff's own Slack ids, so a development machine with the live bot token in its .env can never
# reach a real player. The network is stubbed: a refused send must make no request at all.
class Notifications::Slack::RecipientsTest < ActiveSupport::TestCase
  include NotificationsHelper

  PLAYER = "U0PLAYER01".freeze
  STAFF = "U0STAFF001".freeze
  BLOCKS = [ { type: "section", text: { type: "mrkdwn", text: "Hi" } } ].freeze

  def adapter = Notifications::Slack::WebApiAdapter.new(token: TOKEN)

  def deliver(slack_id, admin_ids:, env: "test", blocks: nil)
    result = nil
    seen = nil
    with_env("ADMIN_SLACK_IDS" => admin_ids) do
      with_rails_env(env) do
        stub_http(response: json_response({ ok: true, channel: "D0CHAN001", ts: "1700000000.000100" })) do |s|
          result = adapter.deliver_dm(slack_id: slack_id, text: "Hi", blocks: blocks)
          seen = s
        end
      end
    end
    [ result, seen ]
  end

  test "outside production a Slack id that is not an admin's is refused before any request, permanently, with nothing about who" do
    %w[test development staging].each do |env|
      logs = capture_logs do
        result, seen = deliver(PLAYER, admin_ids: STAFF, env: env)
        assert_not result.ok?
        assert_equal [ "recipient_not_allowed", false, false ], [ result.error_code, result.retryable, result.systemic ]
        assert_empty seen[:starts]
      end
      assert_includes logs, "notifications.slack.refused"
      assert_not_includes logs, PLAYER
    end
  end

  test "with no ADMIN_SLACK_IDS nobody is allowed outside production" do
    result, seen = deliver(PLAYER, admin_ids: nil)
    assert_equal "recipient_not_allowed", result.error_code
    assert_empty seen[:starts]
  end

  test "an admin's own Slack id is delivered to outside production (the list is read at call time, with spaces tolerated)" do
    result, seen = deliver(STAFF, admin_ids: " U0OTHER001 , #{STAFF} ")
    assert result.ok?
    assert_equal 1, seen[:http].requests.size
  end

  test "an id that only contains an admin's id is not an admin's" do
    assert_equal "recipient_not_allowed", deliver("#{STAFF}X", admin_ids: STAFF).first.error_code
    assert_equal "recipient_not_allowed", deliver("U0STAFF00", admin_ids: STAFF).first.error_code
  end

  test "in production anyone may be messaged" do
    result, seen = deliver(PLAYER, admin_ids: nil, env: "production")
    assert result.ok?
    assert_equal 1, seen[:http].requests.size
  end

  test "inviting someone to a channel follows the same rule" do
    with_env("ADMIN_SLACK_IDS" => STAFF) do
      stub_http(response: json_response({ ok: true })) do |seen|
        assert_equal "recipient_not_allowed", adapter.invite_to_channel(slack_id: PLAYER, channel: "C0CHAN001").error_code
        assert_empty seen[:starts]
      end
    end
  end

  test "blocks are sent beside the text, and Slack's channel and ts come back on the result" do
    result, seen = deliver(STAFF, admin_ids: STAFF, blocks: BLOCKS)
    body = JSON.parse(seen[:http].requests.sole.body)
    assert_equal "Hi", body["text"]
    assert_equal BLOCKS.map { |b| b.deep_stringify_keys }, body["blocks"]
    assert_equal [ "D0CHAN001", "1700000000.000100" ], [ result.channel, result.ts ]
  end

  test "without blocks the payload has none, as before" do
    _result, seen = deliver(STAFF, admin_ids: STAFF)
    assert_not JSON.parse(seen[:http].requests.sole.body).key?("blocks")
  end

  test "a channel or ts that is not a short plain value is dropped" do
    result = nil
    with_env("ADMIN_SLACK_IDS" => STAFF) do
      stub_http(response: json_response({ ok: true, channel: { "id" => "D1" }, ts: "x" * 80 })) { result = adapter.deliver_dm(slack_id: STAFF, text: "Hi") }
    end
    assert result.ok?
    assert_nil result.channel
    assert_nil result.ts
  end
end
