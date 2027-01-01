require "test_helper"
require_relative "../support/ysws_import_helper"

# Someone continuing a project from another YSWS (Crescent, Terra: the same code) answers the normal prize, "When do you usually code?" and
# "How long can you code each day?" screens before the program's pledge, so they get a reminder time and a daily goal like everyone else.
class YswsImportDailyTimeTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.utc(2026, 12, 1, 12) } # the pace grid shrinks as the event ends; the real clock would change the choices daily
  include YswsImportHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:new_user)
    @prize = Prize.paid.first.key
    @hackatime_required = Rails.configuration.x.hackatime.required
    Rails.configuration.x.hackatime.required = false # agreeing may finish onboarding without a Hackatime connection here
  end

  teardown do
    Rails.configuration.x.hackatime.required = @hackatime_required
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: { "email" => user.email, "name" => "Mira K" } })
    post "/auth/hack_club", headers: browser_headers
    follow_redirect!
  end

  def pick_ship(program)
    send("#{program}_ships_for", @user.email, send("#{program}_ship", "rec1"))
    sign_in_as(@user)
    post "/#{program}/ships/#{@user.imported_ships.for_program(program).first.id}"
  end

  def answer_prize = patch("/onboarding/prize", params: { user: { prize_key: @prize } })
  def answer_motivation(value = "friends") = patch("/onboarding/motivation", params: { answer: { value: value } })
  def answer_when(value = "evening") = patch("/onboarding/coding_when", params: { answer: { value: value } })
  def answer_pace(minutes = 30) = patch("/onboarding/schedule", params: { user: { pace_minutes: minutes, coding_time: "20:00", time_zone: "UTC", coding_day_names: User::DAYS } })

  %w[crescent terra].each do |program|
    test "#{program}: prize, then when they code, then how long, then the pledge, and the answers are saved" do
      pick_ship(program)
      assert_redirected_to "/onboarding/prize"
      answer_prize
      assert_redirected_to "/onboarding/motivation"
      answer_motivation
      assert_redirected_to "/onboarding/coding_when"
      follow_redirect!
      assert_select "h1", /When do you usually code/
      answer_when
      assert_redirected_to "/onboarding/schedule"
      follow_redirect!
      assert_select "h1", /How long can you code each day/
      answer_pace(30)
      assert_redirected_to "/#{program}/rules"
      follow_redirect!
      assert_response :success
      assert_select "form[action=?]", "/#{program}/rules"
      assert_equal 30, @user.reload.pace_minutes
      assert_equal "20:00", @user.coding_time
    end

    test "#{program}: the rules and the agree button send someone with no daily goal back to the first unanswered screen" do
      pick_ship(program)
      answer_prize
      get "/#{program}/rules"
      assert_redirected_to "/onboarding/motivation"
      post "/#{program}/rules"
      assert_redirected_to "/onboarding/motivation"
      assert_not @user.reload.onboarded?
      answer_motivation
      get "/#{program}/rules"
      assert_redirected_to "/onboarding/coding_when"
      answer_when
      get "/#{program}/rules"
      assert_redirected_to "/onboarding/schedule"
      post "/#{program}/rules"
      assert_redirected_to "/onboarding/schedule"
      assert_not @user.reload.onboarded?
    end

    test "#{program}: with the goal set, agreeing finishes onboarding and the dashboard keeps that goal" do
      pick_ship(program)
      answer_prize
      answer_motivation
      answer_when
      answer_pace(45)
      post "/#{program}/rules"
      assert_redirected_to "/#{program}/welcome"
      assert @user.reload.onboarded?
      assert_equal 45, @user.pace_minutes
    end

    test "#{program}: coming back to onboarding lands on the first unanswered screen, and Back from the pledge side screens works" do
      pick_ship(program)
      answer_prize
      get "/onboarding"
      assert_redirected_to "/onboarding/motivation"
      answer_motivation
      get "/onboarding"
      assert_redirected_to "/onboarding/coding_when"
      answer_when
      get "/onboarding"
      assert_redirected_to "/onboarding/schedule"
      get "/onboarding/coding_when" # Back from the daily goal
      assert_response :success
      get "/onboarding/motivation" # Back from when they code
      assert_response :success
      get "/onboarding/prize" # Back from motivation
      assert_response :success
      assert_select "h1", /Pick your prize/
    end

    test "#{program}: the progress bar counts the pledge after the two daily screens" do
      pick_ship(program)
      answer_prize
      follow_redirect!
      assert_select "progress[value=?]", "2"
      answer_motivation
      follow_redirect!
      assert_select "progress[value=?]", "3"
      answer_when
      follow_redirect!
      assert_select "progress[value=?]", "4"
      answer_pace(30)
      follow_redirect!
      assert_select "progress[value=?]", "5"
    end

    test "#{program}: the dashboard's change-goal pop-up still saves" do
      pick_ship(program)
      answer_prize
      answer_motivation
      answer_when
      answer_pace(30)
      post "/#{program}/rules"
      patch "/onboarding/schedule", params: { user: { pace_minutes: 60, coding_time: "20:00", time_zone: "UTC" } }, headers: { "Turbo-Frame" => "pace" }
      assert_response :success
      assert_equal 60, @user.reload.pace_minutes
    end

    test "#{program}: start something new goes through the normal onboarding, unchanged" do
      send("#{program}_ships_for", @user.email, send("#{program}_ship", "rec1"))
      sign_in_as(@user)
      post "/#{program}/new"
      assert_redirected_to onboarding_path
      assert_nil YswsImport::Choice.for(@user)
      answer_prize
      assert_redirected_to "/onboarding/motivation"
      answer_motivation
      answer_when
      answer_pace(30)
      assert_redirected_to "/onboarding/account" # signed in, so no signup pledge: the normal path goes on to Hackatime
    end
  end
end
