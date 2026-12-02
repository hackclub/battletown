require "test_helper"
require_relative "../../support/notifications_helper"

# "On the platform": a signed-in page view in the last nps.presence_hours, from nps_states.last_seen_at, written at most every 5 minutes.
class Nps::PresenceTest < ActiveSupport::TestCase
  include NotificationsHelper

  NOW = Time.utc(2026, 11, 12, 12)
  CONFIG = Nps::Config.current

  setup { @user = users(:onboarded) }

  def seen(ago) = NpsState.new(last_seen_at: NOW - ago)

  test "the window is 24 hours, exclusive at the edge" do
    assert Nps::Presence.on_platform?(seen(23.hours + 59.minutes), now: NOW, config: CONFIG)
    assert_not Nps::Presence.on_platform?(seen(24.hours), now: NOW, config: CONFIG)
    assert_not Nps::Presence.on_platform?(seen(24.hours + 1.minute), now: NOW, config: CONFIG)
    assert_not Nps::Presence.on_platform?(NpsState.new, now: NOW, config: CONFIG)
    assert_not Nps::Presence.on_platform?(nil, now: NOW, config: CONFIG)
  end

  test "a stamp is due when there is no row, no time yet, or the time is 5 minutes old" do
    assert Nps::Presence.stale?(nil, now: NOW, config: CONFIG)
    assert Nps::Presence.stale?(NpsState.new, now: NOW, config: CONFIG)
    assert_not Nps::Presence.stale?(seen(4.minutes + 59.seconds), now: NOW, config: CONFIG)
    assert Nps::Presence.stale?(seen(5.minutes), now: NOW, config: CONFIG)
  end

  test "the first stamp creates the person's row with zeroed counters, the next one only moves the time" do
    assert Nps::Presence.stamp!(@user, now: NOW)
    state = NpsState.find_by!(user_id: @user.id)
    assert_equal NOW, state.last_seen_at
    assert_equal [ 0, 0, nil, nil, nil ], [ state.dismissals_in_a_row, state.dms_unanswered_in_a_row, state.last_answered_at, state.last_dismissed_at, state.last_dm_sent_at ]
    state.update!(last_answered_at: NOW - 1.day, dismissals_in_a_row: 2)

    assert Nps::Presence.stamp!(@user, now: NOW + 10.minutes)
    state.reload
    assert_equal NOW + 10.minutes, state.last_seen_at
    assert_equal [ NOW - 1.day, 2 ], [ state.last_answered_at, state.dismissals_in_a_row ], "a stamp never touches the cadence"
    assert_equal 1, NpsState.where(user_id: @user.id).count
  end

  test "a database problem is swallowed and reported by class only" do
    logs = capture_logs do
      stub_method(NpsState, :upsert, ->(*, **) { raise ActiveRecord::StatementInvalid, "secret detail" }) { assert_not Nps::Presence.stamp!(@user, now: NOW) }
    end
    assert_includes logs, "StatementInvalid"
    assert_not_includes logs, "secret detail"
  end
end
