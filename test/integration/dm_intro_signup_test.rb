require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/notifications_helper"
require_relative "../support/dms_helper"

# The intro DM is offered at sign-up: when onboarding finishes, and when a Slack id first appears for someone already onboarded.
class DmIntroSignupTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include NotificationsHelper
  include DmsHelper

  setup do
    OmniAuth.config.test_mode = true
    @hackatime_required = Rails.configuration.x.hackatime.required
    Rails.configuration.x.hackatime.required = false # onboarding may finish without a Hackatime connection here
    DmMessage.where(key: "intro").destroy_all
    @intro = create_dm(key: "intro", max_sends_per_user: 1, counts_toward_caps: false,
                       variants: [ { label: "default", body: "Hi, stay on track to get {goal}.", buttons: [ { "label" => "Unsubscribe", "kind" => "action", "action_id" => "unsubscribe" } ] } ])
  end

  teardown do
    Rails.configuration.x.hackatime.required = @hackatime_required
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "finishing onboarding offers the intro once, with the prize they picked" do
    user = users(:new_user)
    user.update_columns(prize_key: "tshirt", slack_id: "UINTRO0001", project_kind: "game", coding_days: 3, coding_time: "18:30", time_zone: "UTC", onboarding_step: 6)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: { slack_id: "UINTRO0001" } })
    post "/auth/hack_club"
    follow_redirect!

    patch onboarding_step_path("celebrate")

    assert user.reload.onboarded?
    send = DmSend.where(user: user, dm_message: @intro).sole
    assert_equal "queued", send.status
    assert_equal "your *#{Prize.find("tshirt").name}*", send.vars["goal"]
    assert_equal "intro:#{user.id}", send.subject_key

    patch onboarding_step_path("celebrate") # a second submit offers nothing more
    assert_equal 1, DmSend.where(user: user, dm_message: @intro).count
  end

  test "an onboarded player whose Slack id first appears at sign-in is offered the intro" do
    user = users(:onboarded)
    assert_nil user.slack_id
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: { slack_id: "UINTRO0002" } })

    post "/auth/hack_club"
    follow_redirect!

    assert_equal "UINTRO0002", user.reload.slack_id
    assert_equal 1, DmSend.where(user: user, dm_message: @intro).count
  end

  test "someone who already muted gets nothing at sign-up" do
    user = users(:onboarded)
    user.update_columns(dm_muted_at: 1.day.ago)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: { slack_id: "UINTRO0003" } })

    post "/auth/hack_club"
    follow_redirect!

    assert_equal 0, DmSend.count
  end
end
