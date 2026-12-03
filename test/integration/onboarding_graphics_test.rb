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

  test "each thing that stops them gets a row with an icon badge, in the order picked, and no statistic" do
    begin_quiz
    patch onboarding_step_path("made"), params: { answer: { value: "few" } }
    reach_quiz_step("stops")
    patch onboarding_step_path("stops"), params: { answer: { values: %w[lost time] } }
    get onboarding_step_path("stops_answer")
    assert_select "ul.help li.help__row", 2
    assert_select "ul.help li.help__row .help__badge svg", 2
    assert_select "ul.help li.help__row:first-child strong", "Losing interest?"
    assert_no_inline_style
  end

  test "the pace step is a slider with a stop for every pace that finishes in time, and its Continue posts the same param" do
    travel_to Time.utc(2026, 11, 22, 12) do # the paces that finish depend on the days left in the program, so the clock is pinned
      begin_quiz(prize: "mechanical_keyboard")
      reach_quiz_step("schedule")
      get onboarding_step_path("schedule")
      assert_select "input[type=range][min='0'][max='2'][step='1'][value='0']", 1 # 30 hours: 1, 2 and 3 hours a day finish in time
      assert_select ".slider__stop", 3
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
