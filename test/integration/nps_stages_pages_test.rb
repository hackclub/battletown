require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/nps_stages_helper"

# Staged timing on real pages (flags nps, nps_prompt, nps_stages): Orpheus shows when an ask is due, never on the first page of a visit, and costs one
# indexed query for the ask. With nps_stages off the pages behave as before.
class NpsStagesPagesTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include NpsStagesHelper

  setup do
    @user = users(:onboarded)
    Flipper.enable(:nps)
    Flipper.enable(:nps_prompt)
    Flipper.enable(:nps_stages)
    @ask = make_ask(@user, "played", opened_at: 3.days.ago)
  end

  def orpheus? = css_select(".nps-ask").any?

  def ask_queries
    queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries << payload[:sql] if payload[:sql].include?("nps_asks") }
    yield
    queries
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  # Signs in and loads the first page of the visit (the sign-in redirect itself is not a page). Returns whether Orpheus was on it.
  def first_page
    sign_in_as @user
    get dashboard_path
    assert_response :success
    orpheus?
  end

  # --- the first page of a visit ---

  test "Orpheus never appears on the first page of a visit, then shows on the next ones" do
    assert_not first_page
    get dashboard_path
    assert orpheus?
    get projects_path
    assert orpheus?
  end

  test "a long gap between pages starts a new visit, and its first page is quiet again" do
    assert_not first_page
    get dashboard_path
    assert orpheus?
    travel 29.minutes
    get dashboard_path
    assert orpheus?, "29 minutes is still the same visit"
    travel 31.minutes
    get dashboard_path
    assert_not orpheus?, "31 minutes of quiet is a new visit"
    get dashboard_path
    assert orpheus?
  end

  test "it does not depend on an analytics visit: a request that sends Do Not Track, which has none, still gets Orpheus on its second page" do
    sign_in_as @user
    headers = { "DNT" => "1" }
    get dashboard_path, headers: headers
    assert_not orpheus?
    assert_empty AnalyticsVisit.where(user_id: @user.id), "no visit is kept for a Do Not Track request"
    get projects_path, headers: headers
    assert orpheus?, "so the first-page rule cannot lean on one"
  end

  test "an error page does not use up the first page" do
    sign_in_as @user
    get "/projects/#{SecureRandom.hex(4)}-does-not-exist"
    assert_response :not_found
    get dashboard_path
    assert_not orpheus?
    get dashboard_path
    assert orpheus?
  end

  test "pages Orpheus never shows on still count: a visit that began in the Armoury is already under way on the dashboard" do
    sign_in_as @user
    get shop_path
    assert_response :success
    assert_not orpheus?
    get dashboard_path
    assert orpheus?
  end

  # --- cost ---

  test "a page with no ask open reads nps_asks once, and the first page of a visit reads it not at all" do
    @ask.update!(closed_at: Time.current, outcome: "dismissed")
    sign_in_as @user
    assert_empty ask_queries { get dashboard_path }
    second = ask_queries { get dashboard_path }
    assert_equal 1, second.size, "one indexed read for the open ask: #{second.inspect}"
    assert_not orpheus?
  end

  test "a page Orpheus can never be on reads nothing of the survey, however far into the visit" do
    first_page
    assert_empty ask_queries { get shop_path }
  end

  # --- what is shown ---

  test "the prompt is told with its stage, and answering it through the real endpoint closes the ask" do
    first_page
    get dashboard_path
    assert orpheus?
    shown = AnalyticsEvent.find_by!(name: "nps_prompt_shown", user_id: @user.id)
    assert_equal "played", shown.props["stage"]

    window = Nps::WindowToken.generate(@user, Nps::Cadence.verdict(@user, state: nil, staged: true, ask: @ask).window_date)
    post nps_responses_path, params: { nps: { score: 9, improve: "More bosses." }, window: window }, headers: { "ACCEPT" => "application/json" }
    assert_response :created
    assert_equal "answered", @ask.reload.outcome
    assert_equal "played", NpsResponse.find_by!(user_id: @user.id).stage

    get dashboard_path
    assert_not orpheus?, "nothing more until another stage opens"
  end

  test "dismissing through the real endpoint closes the ask for good" do
    first_page
    get dashboard_path
    post nps_dismiss_path, params: { via: "not_now" }, headers: { "ACCEPT" => "application/json" }
    assert_response :no_content
    assert_equal "dismissed", @ask.reload.outcome
    get dashboard_path
    assert_not orpheus?
  end

  test "a person with no open ask is never asked, even though the original clock would have asked long ago" do
    @ask.destroy
    first_page
    get dashboard_path
    assert_not orpheus?
  end

  test "an ask still inside the gap waits" do
    NpsState.create!(user: @user, last_answered_at: 2.days.ago)
    first_page
    get dashboard_path
    assert_not orpheus?
  end

  # --- the flag off ---

  test "with nps_stages off the first page shows Orpheus as it always did, and nothing reads nps_asks" do
    Flipper.disable(:nps_stages)
    @ask.destroy
    sign_in_as @user
    queries = ask_queries { get dashboard_path }
    assert orpheus?, "the original clock: onboarded long ago, never asked, and the first page is no exception"
    assert_empty queries
    assert_empty ask_queries { get dashboard_path }
    assert orpheus?
  end
end
