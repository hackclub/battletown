require "test_helper"
require_relative "../support/profiles_helper"

# Time zones: detected from the browser until the player picks one in Settings, and a change never ends a day whose window is still open.
class TimeZoneSettingsTest < ActionDispatch::IntegrationTest
  include ProfilesHelper

  teardown { reset_omniauth }

  setup do
    @user = make_player("tz")
    sign_in_as(@user)
    @user.update!(time_zone: "UTC", time_zone_source: nil)
  end

  def detect(zone) = patch(settings_time_zone_path, params: { time_zone: zone }, as: :json)

  test "the UTC fallback takes the browser's zone, and keeps following it" do
    detect "America/Toronto"
    assert_response :no_content
    assert_nil response.headers["Set-Cookie"], "a background request never writes the session"
    assert_equal [ "Eastern Time (US & Canada)", "browser" ], @user.reload.values_at(:time_zone, :time_zone_source)

    detect "Asia/Calcutta"
    assert_equal "Kolkata", ActiveSupport::TimeZone[@user.reload.time_zone].tzinfo.name.split("/").last
  end

  test "a chosen zone, a zone of unknown origin and junk are left alone" do
    @user.update!(time_zone: "Tokyo", time_zone_source: "chosen")
    detect "America/Toronto"
    assert_equal "Tokyo", @user.reload.time_zone

    @user.update!(time_zone: "London", time_zone_source: nil)
    detect "America/Toronto"
    assert_equal "London", @user.reload.time_zone

    @user.update!(time_zone: "UTC")
    detect "Mars/Olympus"
    assert_equal "UTC", @user.reload.time_zone
  end

  test "Settings saves a picked zone as chosen, and saving something else does not" do
    get settings_path
    assert_select "select#time_zone option[selected][value=?]", "UTC"

    patch settings_profile_path, params: { time_zone: "UTC", time_zone_was: "UTC" }
    assert_nil @user.reload.time_zone_source

    patch settings_profile_path, params: { time_zone: "Tokyo", time_zone_was: "UTC" }
    assert_equal [ "Tokyo", "chosen" ], @user.reload.values_at(:time_zone, :time_zone_source)
    get settings_path
    assert_select "[data-controller=time-zone-detect]", count: 0
  end

  test "moving east does not end a day whose window is still open" do
    @user.update_columns(signed_up_on: Date.new(2026, 11, 1), time_zone: "Sydney", time_zone_source: "browser")
    HackatimeDayWindow.create!(user: @user, local_date: Date.new(2026, 11, 2), hackatime_uid: "1", starts_at: Time.utc(2026, 11, 2), ends_at: Time.utc(2026, 11, 3))
    now = Time.utc(2026, 11, 2, 22) # 9am on the 3rd in Sydney: the 2nd would have settled at 6am there

    Game::Settle.call(@user, through: now)
    assert_equal [ Date.new(2026, 11, 1) ], DailyResult.where(user_id: @user.id).pluck(:local_date)
    assert_equal Date.new(2026, 11, 2), Game::OpenDates.taking_time(@user, now: now)

    Game::Settle.call(@user, through: Time.utc(2026, 11, 3, 7))
    assert_includes DailyResult.where(user_id: @user.id).pluck(:local_date), Date.new(2026, 11, 2)
  end

  test "a chosen zone is offered the browser's zone when it differs, and nothing else is" do
    @user.update!(time_zone: "Tokyo", time_zone_source: "chosen")
    get settings_time_zone_path, params: { time_zone: "America/Toronto" }, as: :json
    assert_response :success
    assert_nil response.headers["Set-Cookie"]
    assert_equal({ "zone" => "Eastern Time (US & Canada)", "current" => "Tokyo" }, response.parsed_body)

    get settings_time_zone_path, params: { time_zone: "Asia/Tokyo" }, as: :json
    assert_response :no_content
    get settings_time_zone_path, params: { time_zone: "Mars/Olympus" }, as: :json
    assert_response :no_content

    @user.update!(time_zone_source: "browser")
    get settings_time_zone_path, params: { time_zone: "America/Toronto" }, as: :json
    assert_response :no_content
  end

  test "switching saves the browser's zone as chosen" do
    @user.update!(time_zone: "Tokyo", time_zone_source: "chosen")
    post switch_settings_time_zone_path, params: { time_zone: "America/Toronto" }, as: :json
    assert_response :success
    assert_nil response.headers["Set-Cookie"]
    assert_equal [ "Eastern Time (US & Canada)", "chosen" ], @user.reload.values_at(:time_zone, :time_zone_source)

    post switch_settings_time_zone_path, params: { time_zone: "Mars/Olympus" }, as: :json
    assert_response :unprocessable_entity
    assert_equal "Eastern Time (US & Canada)", @user.reload.time_zone
  end

  test "only a chosen zone gets the offer controller" do
    @user.update!(time_zone: "Tokyo", time_zone_source: "chosen")
    get settings_path
    assert_select "[data-controller=time-zone-offer]"
    assert_select "[data-controller=time-zone-detect]", count: 0

    @user.update!(time_zone_source: "browser")
    get settings_path
    assert_select "[data-controller=time-zone-offer]", count: 0
  end
end
