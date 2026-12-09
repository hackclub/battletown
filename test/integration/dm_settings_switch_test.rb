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
