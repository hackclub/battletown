require "test_helper"
require_relative "../support/hackatime_helper"

# Every error on the onboarding steps is a short instruction (what to do), and the day is named when one time is wrong.
class OnboardingMessagesTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.utc(2026, 12, 1, 12) } # the pace grid shrinks as the event ends; the real clock would change the choices daily
  include HackatimeHelper
  setup { OmniAuth.config.test_mode = true }

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def step(name, params = {})
    walk_quiz_to(name) unless %w[age prize].include?(name)
    connect_hackatime_for_session_user if name == "account"
    patch(onboarding_step_path(name), params: { user: params })
  end

  # Hackatime is required to finish the account step, so a test that gets that far has the signed-in person connect first.
  def connect_hackatime_for_session_user
    user = User.find_by(id: session[:user_id])
    connect_hackatime(user, uid: (9000 + user.id).to_s) if user && !user.onboarded? && user.hackatime_connection.nil?
  end

  def anonymous_through(last)
    [
      [ "age", { age_group: "teen" } ],
      [ "prize", { prize_key: "tshirt" } ]
    ].each do |name, params|
      break if name == last

      step(name, params)
    end
  end

  def errors_text = css_select(".error-summary li").map { |li| li.text.squish }

  def refute_old_wording
    assert_no_match(/can't be blank|is too long|must include|must look like|is not included|is invalid|17:30/, response.body)
  end

  test "a missing prize says to pick one, and the line links to the first prize" do
    step("age", age_group: "teen")
    step("prize")
    assert_response :unprocessable_content
    assert_equal [ "Pick a prize to continue" ], errors_text
    assert_select ".error-summary a[href='#user_prize_key_#{Prize.paid.first.key}']", "Pick a prize to continue"
    assert_select "#prize-error", "Pick a prize to continue"
    refute_old_wording
  end

  test "an unknown prize says to pick from the list" do
    step("age", age_group: "teen")
    step("prize", prize_key: "nope")
    assert_equal [ "Pick a prize from the list" ], errors_text
  end

  test "the schedule step tells you what to pick, one line per problem" do
    anonymous_through("schedule")
    step("schedule", coding_time: "", time_zone: "")
    assert_response :unprocessable_content
    assert_equal [ "Choose a time to code", "Pick at least one day" ].sort, errors_text.sort # a missing zone is not an error: the browser's zone, else the saved one, else UTC
    refute_old_wording
  end

  test "a time that is not a time says to use a time like 5:30 pm" do
    anonymous_through("schedule")
    step("schedule", coding_day_names: %w[monday], coding_time: "99:99", time_zone: "UTC")
    assert_equal [ "Use a time like 5:30 pm" ], errors_text
  end

  test "an unknown time zone says to choose from the list" do
    anonymous_through("schedule")
    step("schedule", coding_day_names: %w[monday], coding_time: "18:00", time_zone: "not a zone")
    assert_equal [ "Choose your time zone from the list" ], errors_text
  end

  test "one wrong day time names the day" do
    anonymous_through("schedule")
    step("schedule", coding_day_names: %w[monday friday], coding_time: "18:00", time_zone: "UTC", coding_times: { "monday" => "25:99", "friday" => "09:00" })
    assert_equal [ "Check Monday's time: use something like 5:30 pm" ], errors_text
    refute_old_wording
  end

  test "several wrong day times name every day" do
    anonymous_through("schedule")
    step("schedule", coding_day_names: %w[monday tuesday friday], coding_time: "18:00", time_zone: "UTC",
                     coding_times: { "monday" => "25:99", "tuesday" => "9", "friday" => "09:00" })
    assert_equal [ "Check the times for Monday and Tuesday: use something like 5:30 pm" ], errors_text
  end

  test "a blank answer to how they found us says to write something" do
    user = users(:new_user)
    user.update!(onboarding_step: 5, prize_key: "tshirt")
    sign_in_as user
    connect_hackatime(user)
    get onboarding_step_path("account")
    assert_redirected_to onboarding_step_path("found")
    patch onboarding_step_path("found"), params: { user: { heard_about: "" } }
    assert_response :unprocessable_content
    assert_equal [ "Tell us how you found Battletown" ], errors_text
    assert_select "#user_heard_about-error", "Tell us how you found Battletown"
    assert_select ".error-summary a[href='#user_heard_about_hack_club_slack']"
  end
end
