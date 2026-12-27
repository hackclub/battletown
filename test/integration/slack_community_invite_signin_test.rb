require "test_helper"
require_relative "../support/profiles_helper"
require_relative "../support/notifications_helper"

# Signing in queues the #battletown invite when the Slack id is new or changed, and never breaks the sign-in.
class SlackCommunityInviteSigninTest < ActionDispatch::IntegrationTest
  include ProfilesHelper
  include NotificationsHelper
  include ActiveJob::TestHelper

  setup { @player = make_player("inv", name: "Inv") }

  teardown { reset_omniauth }

  def sign_in_with_slack_id(user, slack_id)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: { "slack_id" => slack_id } })
    post "/auth/hack_club"
    follow_redirect!
  end

  test "a new or changed Slack id queues one invite, an unchanged one queues none" do
    @player.update_columns(slack_id: nil)
    with_env("SLACK_BOT_TOKEN" => TOKEN) do
      assert_enqueued_with(job: SlackCommunityInviteJob, args: [ @player.id ]) { sign_in_with_slack_id(@player, "U0INVITE01") }
      clear_enqueued_jobs
      assert_no_enqueued_jobs(only: SlackCommunityInviteJob) { sign_in_with_slack_id(@player, "U0INVITE01") }
      assert_enqueued_with(job: SlackCommunityInviteJob, args: [ @player.id ]) { sign_in_with_slack_id(@player, "U0INVITE02") }
    end
  end

  test "no invite without the bot token, and a queueing failure does not break sign-in" do
    @player.update_columns(slack_id: nil)
    with_env("SLACK_BOT_TOKEN" => nil) do
      assert_no_enqueued_jobs(only: SlackCommunityInviteJob) { sign_in_with_slack_id(@player, "U0INVITE01") }
    end
    @player.update_columns(slack_id: nil)
    with_env("SLACK_BOT_TOKEN" => TOKEN) do
      stub_method(SlackCommunityInviteJob, :perform_later, ->(*) { raise "queue down" }) { sign_in_with_slack_id(@player, "U0INVITE03") }
    end
    assert_redirected_to dashboard_url
  end
end
