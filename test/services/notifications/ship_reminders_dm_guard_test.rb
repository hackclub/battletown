require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"
require_relative "../../support/ships_test_support"

# While the "ship_reminder_dm" engine message is enabled, the old hours-based scan sends nothing (Dms::CommitShipReminder replaces it).
class Notifications::ShipRemindersDmGuardTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 11, 10, 12)

  setup do
    @user = create_user
    @project = make_project(@user)
    code(@user, Date.new(2026, 11, 7), 6 * 3600)
  end

  def rows = Notification.where(user_id: @user.id, kind: %w[ship_reminder ship_mvp])

  test "with no ship_reminder_dm message, or one switched off, the old scan still queues" do
    assert_equal 1, Notifications::ShipReminders.scan(now: NOW).queued
    rows.delete_all
    create_dm(key: "ship_reminder_dm", enabled: false)
    assert_equal 1, Notifications::ShipReminders.scan(now: NOW).queued
  end

  test "with ship_reminder_dm enabled the old scan sends nothing, and queues again once it is switched off" do
    message = create_dm(key: "ship_reminder_dm")
    result = Notifications::ShipReminders.scan(now: NOW)
    assert_equal [ 0, 0 ], [ result.scanned, result.queued ]
    assert_empty rows

    message.update!(enabled: false)
    assert_equal 1, Notifications::ShipReminders.scan(now: NOW).queued
  end
end
