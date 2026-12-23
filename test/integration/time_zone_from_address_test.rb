require "test_helper"

# The address Hack Club Auth returns is used in memory to default users.time_zone and is never kept.
class TimeZoneFromAddressTest < ActionDispatch::IntegrationTest
  STREET = "742 Evergreen Terrace Apt 9Z".freeze
  POSTAL = "98765-4321".freeze
  CITY = "Springfield-Unique".freeze

  setup { OmniAuth.config.test_mode = true }

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def address(region: "TX", country: "US")
    { "street_address" => STREET, "locality" => CITY, "region" => region, "postal_code" => POSTAL, "country" => country }
  end

  def sign_in_with(uid:, raw_info: {})
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(
      provider: "hack_club", uid: uid, extra: { raw_info: { "name" => "Teen", "email" => "teen@example.com" }.merge(raw_info) }
    )
    post "/auth/hack_club"
    follow_redirect!
  end

  def capture_logs
    io = StringIO.new
    sink = ActiveSupport::Logger.new(io)
    Rails.logger.broadcast_to(sink)
    yield
    io.string
  ensure
    Rails.logger.stop_broadcasting_to(sink)
  end

  test "first sign-in defaults the time zone from the primary address" do
    sign_in_with(uid: "ident!tz-first", raw_info: { "address" => address })
    assert_equal "Central Time (US & Canada)", User.find_by!(hca_uid: "ident!tz-first").time_zone
  end

  test "first sign-in picks the primary entry of an addresses list" do
    sign_in_with(uid: "ident!tz-list", raw_info: { "addresses" => [
      address(country: "FR", region: ""), address(region: "WA").merge("primary" => true)
    ] })
    assert_equal "Pacific Time (US & Canada)", User.find_by!(hca_uid: "ident!tz-list").time_zone
  end

  test "an existing user keeps their chosen time zone on later sign-ins" do
    user = users(:new_user)
    user.update!(time_zone: "Tokyo")
    sign_in_with(uid: user.hca_uid, raw_info: { "address" => address(region: "NY") })
    assert_equal "Tokyo", user.reload.time_zone
  end

  test "a user whose zone is still blank gets it from the address" do
    user = users(:new_user)
    assert_nil user.time_zone
    sign_in_with(uid: user.hca_uid, raw_info: { "address" => address(region: "NY") })
    assert_equal "Eastern Time (US & Canada)", user.reload.time_zone
  end

  test "sign-in without an address still works and leaves the zone blank" do
    sign_in_with(uid: "ident!tz-none")
    user = User.find_by!(hca_uid: "ident!tz-none")
    assert_nil user.time_zone
    assert_redirected_to onboarding_path
  end

  test "an unusable address never blocks sign-in" do
    [ "junk", 12, { "country" => "ZZ" }, [ nil ] ].each_with_index do |value, index|
      sign_in_with(uid: "ident!tz-bad-#{index}", raw_info: { "address" => value })
      assert_redirected_to onboarding_path
      assert_nil User.find_by!(hca_uid: "ident!tz-bad-#{index}").time_zone
    end
  end

  test "the address is not stored anywhere on the user or in the session" do
    sign_in_with(uid: "ident!tz-store", raw_info: { "address" => address })
    user = User.find_by!(hca_uid: "ident!tz-store")
    stored = user.attributes.values.map(&:to_s).join(" ") + session.to_h.to_s
    [ STREET, POSTAL, CITY ].each { |text| assert_not_includes stored, text }
    assert_not_includes user.attributes.keys.join(" "), "address"
    assert_not_includes response.headers.values.join(" "), POSTAL
  end

  test "the address does not appear in the logs" do
    logs = capture_logs { sign_in_with(uid: "ident!tz-log", raw_info: { "address" => address }) }
    assert_includes logs, "SessionsController#create"
    [ STREET, POSTAL, CITY ].each { |text| assert_not_includes logs, text }
  end

  test "address-like params are filtered from request logs" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    filtered = filter.filter("address" => address, "street_address" => STREET, "postal_code" => POSTAL, "locality" => CITY, "region" => "TX")
    assert_not_includes filtered.to_s, STREET
    assert_not_includes filtered.to_s, POSTAL
    assert_not_includes filtered.to_s, CITY
  end

  # -- schedule step ---------------------------------------------------------------------------------

  # Someone already in gets the full schedule form (there is no zone picker and no day picker any more: the browser sends its own zone).
  def at_schedule_step(user)
    user.update!(onboarding_step: 6, onboarded_at: Time.current)
    sign_in_with(uid: user.hca_uid)
    get onboarding_step_path("schedule", edit: 1)
    assert_response :success
  end

  # -- "Every day" -------------------------------------------------------------------------------------

  test "submitting all seven days saves coding_days as 127" do
    user = users(:new_user)
    at_schedule_step(user)
    patch onboarding_step_path("schedule"), params: { user: { coding_day_names: User::DAYS, coding_time: "18:00", time_zone: "UTC" } }
    assert_redirected_to dashboard_path
    assert_equal 127, user.reload.coding_days
  end
end
