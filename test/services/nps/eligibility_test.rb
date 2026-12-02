require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/ships_test_support"

# The two standing questions: who counts as a participant, and who can be reached by Slack (active enough, with a Slack id, in their own
# time zone). When a prompt is due is Nps::CadenceTest.
class Nps::EligibilityTest < ActiveSupport::TestCase
  include NotificationsHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 11, 12, 12)
  TODAY = Date.new(2026, 11, 12)
  CONFIG = Nps::Config.current

  setup do
    @user = create_user
    code(@user, TODAY - 1, 20.minutes.to_i)
  end

  def verdict(user = @user, now: NOW) = Nps::Eligibility.dm_check(user, now: now, config: CONFIG)

  test "an active, onboarded person with a Slack id can be reached" do
    assert verdict.eligible?
    assert Nps::Eligibility.dm_reachable?(@user, now: NOW, config: CONFIG)
  end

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

  test "someone who is not onboarded, has no Slack id or is not a participant is never reachable" do
    assert_equal :not_reachable, verdict(create_user(onboarded_at: nil)).reason
    assert_equal :not_reachable, verdict(create_user(slack_id: nil)).reason
    assert_equal :not_reachable, verdict(create_user(slack_id: "")).reason
    assert_equal :not_reachable, verdict(create_user(hca_uid: "sim!reach")).reason
  end

  test "active means at least 15 counted minutes on at least one of the last 7 local days, today included" do
    quiet = create_user
    code(quiet, TODAY - 1, 14.minutes.to_i + 59)
    assert_equal :not_active, verdict(quiet).reason

    code(quiet, TODAY - 1, 1) # exactly 15 minutes now
    assert verdict(quiet).eligible?

    edge = create_user
    code(edge, TODAY - 6, 15.minutes.to_i) # the 7th local day back counting today
    assert verdict(edge).eligible?
    old = create_user
    code(old, TODAY - 7, 3600)
    assert_equal :not_active, verdict(old).reason
    today_only = create_user
    code(today_only, TODAY, 900)
    assert verdict(today_only).eligible?
  end

  test "several small days do not add up: one day must reach the threshold" do
    spread = create_user
    3.times { |i| code(spread, TODAY - i, 8.minutes.to_i) }
    assert_equal :not_active, verdict(spread).reason
  end

  test "time before the person signed up does not count" do
    newcomer = create_user(created_at: Time.utc(2026, 11, 11, 12))
    code(newcomer, Date.new(2026, 11, 5), 3600)
    assert_equal :not_active, verdict(newcomer).reason
  end

  test "the active days follow the person's own local date" do
    # 2026-11-12 03:00 UTC is still the 11th in Los Angeles and already the 12th in UTC.
    now = Time.utc(2026, 11, 12, 3)
    la = create_user(time_zone: "Pacific Time (US & Canada)")
    code(la, Date.new(2026, 11, 4), 3600) # 7 local days back from the 11th is the 5th: too old
    assert_equal :not_active, verdict(la, now: now).reason
    code(la, Date.new(2026, 11, 5), 900)
    assert verdict(la, now: now).eligible?

    utc = create_user
    code(utc, Date.new(2026, 11, 5), 900) # 7 UTC days back from the 12th is the 6th
    assert_equal :not_active, verdict(utc, now: now).reason
  end

  test "the subject id, window date and key round-trip, and a bad subject id is nil" do
    assert_equal 20261112, Nps::Eligibility.subject_id(TODAY)
    assert_equal TODAY, Nps::Eligibility.window_date(20261112)
    assert_nil Nps::Eligibility.window_date(20269999)
    assert_nil Nps::Eligibility.window_date(nil)
    assert_equal "nps_prompt:#{@user.id}:2026-11-12", Nps::Eligibility.key(@user, TODAY)
  end
end
