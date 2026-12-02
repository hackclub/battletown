require "test_helper"

# The survey's analytics events: enums only, once per person and prompt, never free text.
class Nps::AnalyticsTest < ActiveSupport::TestCase
  setup { @user = users(:onboarded) }

  DATE = Date.new(2026, 11, 12)

  test "the new events are declared with enum properties only" do
    %w[nps_prompt_shown nps_prompt_dismissed nps_dm_skipped nps_airtable_halt nps_answered].each { |name| assert_includes Analytics::Events.names, name }
    assert_equal({ "channel" => "orpheus", "nth" => "3plus" }, Analytics::Events.clean(:nps_prompt_shown, channel: "orpheus", nth: "3plus"))
    assert_raises(Analytics::Events::Invalid) { Analytics::Events.clean(:nps_prompt_shown, channel: "email", nth: "1") }
    assert_raises(Analytics::Events::Invalid) { Analytics::Events.clean(:nps_dm_skipped, reason: "because i said so") }
    assert_raises(Analytics::Events::Invalid) { Analytics::Events.clean(:nps_prompt_dismissed, via: "shoo", streak: "1", user_note: "x") }
    assert_raises(Analytics::Events::Invalid) { Analytics::Events.clean(:nps_answered, score: 9, band: "promoter", has_comment: true, source: "email") }
  end

  test "a prompt shown is one event per person, window and channel, however often it is reported" do
    3.times { Analytics::Product.nps_prompt_shown(@user, channel: "orpheus", window_date: DATE, nth: 1) }
    assert_equal 1, AnalyticsEvent.where(name: "nps_prompt_shown").count
    Analytics::Product.nps_prompt_shown(@user, channel: "slack_dm", window_date: DATE, nth: 4)
    Analytics::Product.nps_prompt_shown(@user, channel: "orpheus", window_date: DATE + 3, nth: 2)
    assert_equal 3, AnalyticsEvent.where(name: "nps_prompt_shown").count
    assert_tracked(:nps_prompt_shown, channel: "slack_dm", nth: "3plus")
  end

  test "a skipped DM is one event per person, window and reason" do
    2.times { Analytics::Product.nps_dm_skipped(@user, reason: "on_platform", window_date: DATE) }
    Analytics::Product.nps_dm_skipped(@user, reason: "dm_cap", window_date: DATE)
    assert_equal 2, AnalyticsEvent.where(name: "nps_dm_skipped").count
  end

  test "nothing is recorded for staff or simulated players" do
    ghost = User.create!(hca_uid: "sim!analytics", onboarded_at: Time.utc(2026, 11, 1))
    Analytics::Product.nps_prompt_shown(ghost, channel: "orpheus", window_date: DATE, nth: 1)
    Analytics::Product.nps_prompt_dismissed(ghost, via: "shoo", streak: 1)
    assert_equal 0, AnalyticsEvent.where(user_id: ghost.id).count
  end
end
