require "test_helper"
require_relative "../support/notifications_helper"

class SlackCommunityInviteJobTest < ActiveJob::TestCase
  include NotificationsHelper

  setup do
    @user = create_user("INV1")
    admit_slack_ids(@user.slack_id) # the real adapter only messages staff ids outside production
  end
  teardown { restore_slack_ids }

  def invite(response: nil, error: nil, token: TOKEN, channel: nil)
    seen = nil
    logs = capture_logs do
      with_env("SLACK_BOT_TOKEN" => token, "SLACK_COMMUNITY_CHANNEL_ID" => channel) do
        stub_http(response: response, error: error) do |s|
          SlackCommunityInviteJob.perform_now(@user.id)
          seen = s
        end
      end
    end
    [ seen, logs ]
  end

  def request_body(seen) = JSON.parse(seen[:http].requests.sole.body)

  test "invites the player into the default community channel with the bot token" do
    seen, logs = invite(response: json_response({ ok: true }))
    assert_equal "slack.com", seen[:starts].sole[:host]
    request = seen[:http].requests.sole
    assert_equal "/api/conversations.invite", request.path
    assert_equal "Bearer #{TOKEN}", request["Authorization"]
    assert_equal({ "channel" => "C0CP00VR60Y", "users" => @user.slack_id }, request_body(seen))
    assert_not_includes logs, "SlackCommunityInviteJob"
  end

  test "SLACK_COMMUNITY_CHANNEL_ID overrides the channel" do
    seen, = invite(response: json_response({ ok: true }), channel: "C0OTHER0001")
    assert_equal "C0OTHER0001", request_body(seen)["channel"]
  end

  test "already_in_channel is success and logs nothing" do
    _, logs = invite(response: json_response({ ok: false, error: "already_in_channel" }))
    assert_not_includes logs, "invite failed"
  end

  test "an error is logged as one line without the token and is not retried" do
    %w[not_in_channel missing_scope channel_not_found].each do |code|
      assert_no_enqueued_jobs do
        _, logs = invite(response: json_response({ ok: false, error: code }))
        assert_equal 1, logs.lines.count { |line| line.include?("invite failed (#{code})") }
        assert_not_includes logs, TOKEN
        assert_not_includes logs, @user.slack_id
      end
    end
  end

  test "a network failure retries a limited number of times" do
    assert_enqueued_with(job: SlackCommunityInviteJob, args: [ @user.id, 2 ]) { invite(error: Timeout::Error.new) }
    clear_enqueued_jobs
    with_env("SLACK_BOT_TOKEN" => TOKEN) do
      stub_http(error: Timeout::Error.new) { SlackCommunityInviteJob.perform_now(@user.id, SlackCommunityInviteJob::MAX_ATTEMPTS) }
    end
    assert_no_enqueued_jobs
  end

  test "without a bot token it does nothing, and a missing user or unexpected failure never raises" do
    seen, = invite(token: nil, response: json_response({ ok: true }))
    assert_empty seen[:starts]
    assert_nothing_raised { SlackCommunityInviteJob.perform_now(0) }
    stub_method(Notifications::Slack::WebApiAdapter, :new, ->(*) { raise "boom" }) do
      with_env("SLACK_BOT_TOKEN" => TOKEN) { assert_nothing_raised { SlackCommunityInviteJob.perform_now(@user.id) } }
    end
  end

  test "enqueue_for queues only with a Slack id and a token" do
    with_env("SLACK_BOT_TOKEN" => TOKEN) do
      assert_enqueued_with(job: SlackCommunityInviteJob, args: [ @user.id ]) { SlackCommunityInviteJob.enqueue_for(@user) }
      @user.update_columns(slack_id: nil)
      assert_no_enqueued_jobs { SlackCommunityInviteJob.enqueue_for(@user) }
    end
    @user.update_columns(slack_id: "U0INV00001")
    with_env("SLACK_BOT_TOKEN" => nil) { assert_no_enqueued_jobs { SlackCommunityInviteJob.enqueue_for(@user) } }
  end

  test "slack:invite_all_to_community queues one job per player with a Slack id" do
    require "rake"
    Rails.application.load_tasks unless Rake::Task.task_defined?("slack:invite_all_to_community")
    User.where.not(id: @user.id).update_all(slack_id: nil)
    task = Rake::Task["slack:invite_all_to_community"]
    task.reenable
    with_env("SLACK_BOT_TOKEN" => TOKEN) do
      assert_enqueued_jobs 1, only: SlackCommunityInviteJob do
        assert_match(/queued 1 invites/, capture_io { task.invoke }.first)
      end
    end
  end
end
