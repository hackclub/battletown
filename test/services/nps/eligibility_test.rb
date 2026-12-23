require "test_helper"
require_relative "../../support/notifications_helper"

# Who counts as a participant (the only people ever asked or pushed anywhere). When a prompt is due is Nps::CadenceTest.
class Nps::EligibilityTest < ActiveSupport::TestCase
  include NotificationsHelper

  setup { @user = create_user }

  test "participants are onboarded players: not staff, simulated players or listed testers, and nobody who has not finished onboarding" do
    assert Nps::Eligibility.participant?(@user)
    assert_not Nps::Eligibility.participant?(nil)
    assert_not Nps::Eligibility.participant?(create_user(onboarded_at: nil))
    assert_not Nps::Eligibility.participant?(create_user(hca_uid: "sim!one"))
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = @user.hca_uid
    assert_not Nps::Eligibility.participant?(@user)
  ensure
    ENV.delete("ANALYTICS_EXCLUDE_HCA_UIDS")
  end

  test "a Slack id and recent coding do not matter any more: the survey is in-app only, so there is nothing to reach" do
    assert Nps::Eligibility.participant?(create_user(slack_id: nil))
    assert_not Nps::Eligibility.respond_to?(:dm_check)
    assert_not Nps::Eligibility.respond_to?(:dm_reachable?)
  end
end
