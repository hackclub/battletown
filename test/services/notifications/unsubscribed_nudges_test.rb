require "test_helper"
require_relative "../../support/notifications_helper"

# Unsubscribing (or "Only coin and streak alerts") stops every nudge, from both message systems. A player unsubscribed four times and still got the daily
# reminder, because the mute was only read by the DM engine. The kinds come from the model, so a kind added later is covered without touching this file.
class Notifications::UnsubscribedNudgesTest < ActiveSupport::TestCase
  include NotificationsHelper

  # create_user is onboarded, all days, 18:30 UTC.
  DUE = Time.utc(2026, 11, 11, 18, 30)
  STOPS = { "unsubscribed" => :dm_muted_at, "only coin and streak alerts" => :dm_critical_only_at }.freeze

  setup { @user = create_user }

  def run_dispatcher(adapter, now: DUE + 1.minute)
    with_env("NOTIFICATIONS_ENABLED" => "true") { Notifications::Dispatcher.run(now: now, adapter: adapter) }
  end

  STOPS.each do |name, column|
    test "#{name}: no nudge kind may be queued, whatever its own switch says" do
      Notifications::Preferences.update!(@user, Notification::NUDGE_KINDS.index_with { true })
      @user.update_columns(column => Time.current)
      Notification::NUDGE_KINDS.each do |kind|
        assert_not Notifications::Preferences.enabled?(@user, kind), kind
        next if kind == Notifications::Scheduler::KIND

        assert_nil Notifications::Outbox.enqueue(user: @user, kind: kind, subject_id: 1, key: "test:#{kind}"), kind
      end
      assert_nil Notifications::Scheduler.schedule_next(@user, now: DUE - 6.hours)
    end

    test "#{name}: a nudge that was already queued is never delivered, and no next reminder is queued" do
      reminder = Notifications::Scheduler.schedule_next(@user, now: DUE - 6.hours)
      others = (Notification::NUDGE_KINDS - [ Notifications::Scheduler::KIND ]).map do |kind|
        Notifications::Outbox.enqueue(user: @user, kind: kind, subject_id: 1, key: "test:#{kind}", now: DUE)
      end
      @user.update_columns(column => Time.current)
      adapter = FakeAdapter.new
      rows = [ reminder, *others ]
      rows.size.times { run_dispatcher(adapter) } # one message per person per run

      assert_empty adapter.calls
      assert_equal [ %w[cancelled opted_out] ], rows.map { |row| row.reload.values_at(:status, :last_error_code) }.uniq
      assert_empty Notification.pending
    end

    test "#{name}: results of what the player did still come" do
      @user.update_columns(column => Time.current)
      Notification::TRANSACTIONAL_KINDS.each { |kind| assert Notifications::Preferences.enabled?(@user, kind), kind }
    end
  end

  test "every kind that is sent is a nudge, a result or an engine DM" do
    assert_equal Notification::ACTIVE_KINDS.sort, (Notification::NUDGE_KINDS + Notification::TRANSACTIONAL_KINDS + Notification::ENGINE_KINDS).sort
    assert_includes Notification::NUDGE_KINDS, "daily_reminder"
  end

  test "an engine DM stops when unsubscribed, and the engine keeps choosing its own alerts at coin and streak only" do
    @user.update_columns(dm_critical_only_at: Time.current)
    assert Notifications::Preferences.enabled?(@user, "dm")
    assert Notifications::Preferences.switched_on?(@user, "ship_reminder"), "a coin alert that shares the ship reminder's switch is not stopped by it"
    @user.mute_dms!
    assert_not Notifications::Preferences.enabled?(@user, "dm")
  end

  test "turning DMs back on brings the daily reminder back" do
    @user.mute_dms!
    assert_nil Notifications::Scheduler.schedule_next(@user, now: DUE - 6.hours)
    @user.unmute_dms!
    assert_equal DUE, Notifications::Scheduler.schedule_next(@user, now: DUE - 6.hours).scheduled_for
  end
end
