require "test_helper"
require_relative "../support/dau_support"
require_relative "../support/stub_method"

# The platform-use half of the daily active people: a day of presence (analytics_site_days) written from a signed-in page view, once per person
# per day, and what it must not be written for.
class PlatformPresenceTest < ActionDispatch::IntegrationTest
  include DauSupport

  setup do
    OmniAuth.config.test_mode = true
    @original_admins = ENV["ADMIN_HCA_UIDS"]
    @person = users(:onboarded)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    @original_admins.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_admins
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club", headers: browser_headers
    follow_redirect!
  end

  def days = AnalyticsSiteDay.where(user: @person).pluck(:day)

  test "a signed-in page view writes one row for the day, however many pages they open" do
    sign_in_as @person
    3.times { get "/dashboard", headers: browser_headers }
    assert_equal [ Time.current.utc.to_date ], days
  end

  test "it is written only for a real page view: not JSON, an asset, a Turbo Frame, an XHR, a HEAD or a POST" do
    sign_in_as @person
    AnalyticsSiteDay.delete_all
    get "/dashboard", headers: browser_headers("Accept" => "application/json")
    get "/dashboard", headers: browser_headers("Turbo-Frame" => "lazy")
    get "/dashboard", headers: browser_headers("X-Requested-With" => "XMLHttpRequest")
    head "/dashboard", headers: browser_headers
    get "/assets/does-not-exist.css", headers: browser_headers
    get "/cable", headers: browser_headers
    post "/dashboard", headers: browser_headers
    assert_empty days
    get "/dashboard", headers: browser_headers
    assert_equal 1, days.size
  end

  test "a signed-out visit writes nothing, and a script, a prefetch and an opted-out browser leave nothing" do
    get "/", headers: browser_headers
    assert_equal 0, AnalyticsSiteDay.count
    sign_in_as @person
    AnalyticsSiteDay.delete_all
    get "/dashboard"
    get "/dashboard", headers: browser_headers("Sec-Purpose" => "prefetch")
    get "/dashboard", headers: browser_headers("DNT" => "1")
    assert_empty days
  end

  test "the NPS survey page opened from a Slack link is not platform use, even when the person is signed in" do
    Flipper.enable(:nps)
    sign_in_as @person
    AnalyticsSiteDay.delete_all
    get feedback_path(Nps::Token.generate(@person, Date.new(2026, 11, 12), now: Time.current)), headers: browser_headers
    assert_response :success
    assert_empty days
    get "/dashboard", headers: browser_headers
    assert_equal 1, days.size
  end

  test "a failure writing the day never fails the page" do
    sign_in_as @person
    AnalyticsSiteDay.delete_all
    boom = ->(*) { raise ActiveRecord::StatementInvalid, "boom" }
    stub_method(Analytics, :strict?, ->(*) { false }) do
      stub_method(AnalyticsSiteDay, :touch, boom) do
        get "/dashboard", headers: browser_headers
      end
    end
    assert_response :success
    assert_empty days
  end

  test "a second write for the same person and day (a race, a cold cache) is a no-op, not an error" do
    AnalyticsSiteDay.touch(@person)
    assert_nothing_raised { AnalyticsSiteDay.touch(@person) }
    assert_equal 1, days.size
    assert_raises(ActiveRecord::RecordNotUnique) { AnalyticsSiteDay.create!(user: @person, day: days.first) }
  end

  test "staff and the kill switch leave nothing" do
    ENV["ADMIN_HCA_UIDS"] = @person.hca_uid
    sign_in_as @person
    get "/dashboard", headers: browser_headers
    assert_empty days
    ENV.delete("ADMIN_HCA_UIDS")
    sign_in_as @person
    Flipper.enable(:analytics_paused)
    get "/dashboard", headers: browser_headers
    assert_empty days
  ensure
    Flipper.disable(:analytics_paused)
  end

  test "deleting the person deletes their days of presence (the database cascade Privacy::Deleter relies on; the privacy guard tests list the table)" do
    AnalyticsSiteDay.touch(@person)
    assert_equal 1, days.size
    User.where(id: @person.id).delete_all
    assert_empty AnalyticsSiteDay.where(user_id: @person.id)
  end
end
