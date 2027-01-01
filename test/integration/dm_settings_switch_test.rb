require "test_helper"
require_relative "../support/admin_sign_in"

# The "Battletown DMs" switch in the Notifications section of Settings: one switch for every engine DM (users.dm_muted_at, through User#mute_dms!).
class DmSettingsSwitchTest < ActionDispatch::IntegrationTest
  include AdminSignIn

  setup do
    @user = users(:onboarded)
    sign_in_as(@user)
  end

  test "the section shows the switch, on by default" do
    get settings_path
    assert_select "input[type=checkbox][name=dms_enabled][checked]"
    assert_select "input[type=hidden][name=dms_enabled][value='0']"
    assert_select "label[for=dms_enabled] .notification-settings__title", "Battletown DMs"
  end

  test "switching it off mutes engine DMs, and the page then shows it off" do
    patch settings_notifications_path, params: { dms_enabled: "0" }
    assert @user.reload.dm_muted_at
    get settings_path
    assert_select "input[type=checkbox][name=dms_enabled]"
    assert_select "input[type=checkbox][name=dms_enabled][checked]", count: 0
  end

  test "switching it back on clears the mute" do
    @user.mute_dms!
    patch settings_notifications_path, params: { dms_enabled: "1" }
    assert_nil @user.reload.dm_muted_at
  end

  test "switching it off also cancels the queued daily reminder and says it is paused; switching it on brings it back" do
    @user.update_columns(slack_id: "U0TESTMUTE", coding_days: 127, coding_time: "18:30", time_zone: "Etc/UTC")
    assert Notifications::Scheduler.schedule_next(@user)&.pending?
    patch settings_notifications_path, params: { dms_enabled: "0", preferences: { daily_reminder: "1" } }
    assert_empty Notification.pending.where(user_id: @user.id)
    get settings_path
    assert_select "#preferences_daily_reminder_hint", /Paused while Battletown DMs is off\./
    assert_select "#preferences_ship_approved_hint", text: /Paused/, count: 0
    patch settings_notifications_path, params: { dms_enabled: "1" }
    assert_equal 1, Notification.pending.where(user_id: @user.id, kind: "daily_reminder").count
    get settings_path
    assert_select "#preferences_daily_reminder_hint", text: /Paused/, count: 0
  end

  test "a form without the field, or with a stray value, changes nothing" do
    @user.mute_dms!
    stamp = @user.reload.dm_muted_at
    patch settings_notifications_path, params: { preferences: { ship_reminder: "1" } }
    patch settings_notifications_path, params: { dms_enabled: "maybe" }
    assert_equal stamp, @user.reload.dm_muted_at
  end

  test "engine kinds still have no switch of their own" do
    get settings_path
    assert_select "input[name='preferences[dm]']", count: 0
  end
end

# The "Only coin and streak alerts" switch next to it (users.dm_critical_only_at): the decider's Critical-only level.
class DmCriticalOnlySwitchTest < ActionDispatch::IntegrationTest
  include AdminSignIn

  setup do
    @user = users(:onboarded)
    sign_in_as(@user)
  end

  test "the section shows the switch, off by default, with its own words" do
    get settings_path
    assert_select "input[type=checkbox][name=dms_critical_only]"
    assert_select "input[type=checkbox][name=dms_critical_only][checked]", count: 0
    assert_select "label[for=dms_critical_only] .notification-settings__title", "Only coin and streak alerts"
  end

  test "switching it on sets the level to critical-only, off clears it, a stray value changes nothing" do
    patch settings_notifications_path, params: { dms_critical_only: "1" }
    assert @user.reload.dms_critical_only?
    assert_equal :critical_only, Dms::Pacing::Fatigue.level(@user, now: Time.current)
    patch settings_notifications_path, params: { dms_critical_only: "maybe" }
    assert @user.reload.dms_critical_only?
    patch settings_notifications_path, params: { dms_critical_only: "0" }
    assert_not @user.reload.dms_critical_only?
  end

  test "it is independent of the Battletown DMs switch" do
    patch settings_notifications_path, params: { dms_enabled: "0", dms_critical_only: "1" }
    @user.reload
    assert @user.dms_muted?
    assert @user.dms_critical_only?
  end
end
