require "test_helper"
require_relative "../support/admin_sign_in"

# /admin/stats.json: aggregates for the external stats page. Staff only, never cached, no person in it.
class AdminStatsTest < ActionDispatch::IntegrationTest
  include AdminSignIn

  test "a non-admin gets the same 404 as an unknown path" do
    get "/admin/stats.json"
    assert_response :not_found
    get "/admin/stats"
    assert_response :not_found
  end

  test "staff get the queues, daily active people and approved projects" do
    as_admin
    get "/admin/stats"

    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    json = JSON.parse(response.body)
    assert_equal "battletown", json["program"]
    assert_equal %w[flagged fulfillment review], json["queues"].keys.sort
    assert_equal %w[count oldest_at], json["queues"]["review"].keys.sort
    assert_equal StatsJson::DAYS, json["daily_active_users"].size
    assert_equal Ship.where(status: "approved", user_id: User.analytics_included.select(:id)).count, json["weighted_projects"]["total"]
    assert_equal json["weighted_projects"]["total"], json["weighted_projects"]["by_day"].sum { |row| row["count"] }
  end
end
