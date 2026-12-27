require "test_helper"

# Dms::Pacing::Quiet: quiet hours 22:00 to 07:00 (from notifications.yml), 08:30 on weekend mornings, the night-owl rule and the pre-quiet slot. No database.
class Dms::Pacing::QuietTest < ActiveSupport::TestCase
  ZONE = ActiveSupport::TimeZone["UTC"]

  def hold(instant, last_activity_at: nil) = Dms::Pacing::Quiet.hold(instant, ZONE, last_activity_at: last_activity_at)

  test "outside quiet hours nothing is held" do
    assert_nil hold(Time.utc(2026, 12, 9, 7, 0)) # a Wednesday
    assert_nil hold(Time.utc(2026, 12, 9, 12, 0))
    assert_nil hold(Time.utc(2026, 12, 9, 21, 59))
  end

  test "22:00 to 07:00 is quiet on a weekday, and the hold lifts at 07:00" do
    held = hold(Time.utc(2026, 12, 9, 22, 0))
    assert_equal [ :quiet_hours, Time.utc(2026, 12, 10, 7, 0) ], [ held.reason, held.until ]
    assert_equal Time.utc(2026, 12, 9, 7, 0), hold(Time.utc(2026, 12, 9, 6, 59)).until
  end

  test "a Saturday or Sunday morning stays quiet until 08:30" do
    assert_equal :quiet_hours, hold(Time.utc(2026, 12, 12, 8, 29)).reason # Saturday
    assert_equal Time.utc(2026, 12, 12, 8, 30), hold(Time.utc(2026, 12, 12, 8, 0)).until
    assert_nil hold(Time.utc(2026, 12, 12, 8, 30))
    assert_equal :quiet_hours, hold(Time.utc(2026, 12, 13, 7, 30)).reason # Sunday
    assert_nil hold(Time.utc(2026, 12, 14, 7, 30)) # Monday: back to 07:00
  end

  test "Friday night runs into Saturday morning: 08:30" do
    assert_equal Time.utc(2026, 12, 12, 8, 30), hold(Time.utc(2026, 12, 11, 23, 0)).until
  end

  test "night owl: after activity in quiet hours nothing goes until 5 hours later" do
    last = Time.utc(2026, 12, 9, 2, 30) # Wednesday 02:30
    assert_nil hold(Time.utc(2026, 12, 9, 7, 30), last_activity_at: last)
    assert_equal :night_owl, hold(Time.utc(2026, 12, 9, 7, 29), last_activity_at: Time.utc(2026, 12, 9, 3, 0)).reason
    assert_nil hold(Time.utc(2026, 12, 9, 8, 0), last_activity_at: Time.utc(2026, 12, 9, 3, 0))
  end

  test "activity outside quiet hours never triggers the night-owl hold" do
    assert_nil hold(Time.utc(2026, 12, 9, 7, 0), last_activity_at: Time.utc(2026, 12, 8, 21, 0))
  end

  test "the pre-quiet slot is 21:45 until quiet hours start" do
    assert Dms::Pacing::Quiet.pre_quiet?(Time.utc(2026, 12, 9, 21, 45), ZONE)
    assert Dms::Pacing::Quiet.pre_quiet?(Time.utc(2026, 12, 9, 21, 59), ZONE)
    assert_not Dms::Pacing::Quiet.pre_quiet?(Time.utc(2026, 12, 9, 21, 44), ZONE)
    assert_not Dms::Pacing::Quiet.pre_quiet?(Time.utc(2026, 12, 9, 22, 0), ZONE)
  end

  test "it is the player's own clock: 22:30 in Tokyo is 13:30 UTC" do
    tokyo = ActiveSupport::TimeZone["Asia/Tokyo"]
    assert_equal :quiet_hours, Dms::Pacing::Quiet.hold(Time.utc(2026, 12, 9, 13, 30), tokyo).reason
    assert_nil Dms::Pacing::Quiet.hold(Time.utc(2026, 12, 9, 22, 30), tokyo)
  end
end
