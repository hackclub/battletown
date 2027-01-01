require "test_helper"

# The animated graphics of the quiz's info screens: flat inline SVG with the words they carry, and never an inline style (the CSP forbids it).
class OnboardingGraphicsTest < ActionDispatch::IntegrationTest
  def begin_quiz(prize: "tshirt")
    patch onboarding_step_path("age"), params: { user: { age_group: "teen" } }
    patch onboarding_step_path("prize"), params: { user: { prize_key: prize } }
  end

  def open_step(key, prize: "tshirt")
    begin_quiz(prize: prize)
    reach_quiz_step(key)
    get onboarding_step_path(key)
    assert_response :success
  end

  def assert_no_inline_style = assert_select "[style]", 0

  test "the pace step is a slider with a stop for every pace that finishes in time, and its Continue posts the same param" do
    travel_to Time.utc(2026, 11, 22, 12) do # the paces that finish depend on the days left in the program, so the clock is pinned
      begin_quiz(prize: "mechanical_keyboard")
      reach_quiz_step("schedule")
      get onboarding_step_path("schedule")
      assert_select "input[type=range][min='0'][max='4'][step='1'][value='0']", 1 # 30 hours: 1, 2, 3, 4 and 5 hours a day finish in time
      assert_select ".ob-slider__stop", 5
      assert_select "input[type=hidden][name='user[pace_minutes]'][value='60']", 1
      assert_select ".onboarding__actions .btn", /Continue/
      assert_no_inline_style
      patch onboarding_step_path("schedule"), params: { user: { pace_minutes: 120, coding_day_names: %w[monday], coding_time: "18:00", time_zone: "UTC" } }
      assert_response :redirect
      get onboarding_step_path("schedule")
      assert_select "input[type=range][value='1']", 1 # going back restores the stop
    end
  end
end
