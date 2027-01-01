require "test_helper"

# The screens between the prize and the sign-up (Onboarding::Flow). Since 2026-12-08 the only one left is the daily-goal slider.
class OnboardingQuizTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.utc(2026, 12, 1, 12) } # the pace grid shrinks as the event ends; the real clock would change the choices daily
  def begin_quiz(prize: "tshirt", coding_when: nil)
    patch onboarding_step_path("age"), params: { user: { age_group: "teen" } }
    patch onboarding_step_path("prize"), params: { user: { prize_key: prize } }
    patch onboarding_step_path("motivation"), params: { answer: { value: "friends" } } if coding_when
    patch onboarding_step_path("coding_when"), params: { answer: { value: coding_when } } if coding_when
  end

  test "after the prize comes what motivates them: five rows, the answer is saved on the account at sign-up" do
    begin_quiz
    assert_redirected_to onboarding_step_path("motivation")
    get onboarding_step_path("motivation")
    assert_select "h1", "What brings you to Battletown?"
    labels = css_select("label, button").map { |node| node.text.squish }
    [ "The prize", "Doing it with friends", "Learning to code", "Building something real", "A daily challenge or streak" ].each do |label|
      assert labels.any? { |text| text.include?(label) }, "missing #{label}"
    end
    patch onboarding_step_path("motivation"), params: { answer: { value: "nonsense" } }
    assert_response :unprocessable_content
    patch onboarding_step_path("motivation"), params: { answer: { value: "learning" } }
    assert_redirected_to onboarding_step_path("coding_when")
    get onboarding_step_path("coding_when")
    assert_response :success
  end

  test "after the prize comes when they code, then the daily goal, then the sign-up" do
    begin_quiz
    patch onboarding_step_path("motivation"), params: { answer: { value: "prize" } }
    assert_redirected_to onboarding_step_path("coding_when")
    get onboarding_step_path("coding_when")
    assert_select "h1", "When do you usually code?"
    labels = css_select("label, button").map { |node| node.text.squish }
    [ "In the morning, around 7am", "After school, around 4pm", "In the evening, around 7pm", "Late at night, around 9pm" ].each do |label|
      assert labels.any? { |text| text.include?(label) }, "missing #{label}"
    end
    patch onboarding_step_path("coding_when"), params: { answer: { value: "evening" } }
    assert_redirected_to onboarding_step_path("schedule")
    get onboarding_step_path("schedule")
    assert_select "input[type=hidden][name='user[coding_time]'][value='19:00']" # the picked time becomes the reminder time
    patch onboarding_step_path("schedule"), params: { user: { coding_day_names: %w[monday], coding_time: "18:00", time_zone: "UTC", pace_minutes: 60 } }
    assert_redirected_to onboarding_step_path("signup")
  end

  test "the screens that were taken out send an old tab or bookmark back to the flow" do
    begin_quiz
    %w[made support stops stops_answer].each do |gone|
      get "/onboarding/#{gone}"
      assert_redirected_to "/onboarding", gone
      patch "/onboarding/#{gone}", params: { answer: { value: "few" } }
      assert_redirected_to "/onboarding", gone
    end
    get onboarding_path
    assert_redirected_to onboarding_step_path("motivation")
  end

  test "a person saved at the old project phase resumes at when they code" do
    user = users(:new_user)
    user.update!(onboarding_step: 2)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
    get onboarding_path
    assert_redirected_to onboarding_step_path("coding_when")
  end

  test "a screen further on cannot be opened before the ones before it" do
    begin_quiz
    get onboarding_step_path("signup")
    assert_redirected_to onboarding_step_path("motivation")
  end

  test "the pace step offers only paces that finish within the program, for the small and the big prizes" do
    # The paces that finish depend on the days left in the program, so the clock is pinned (the answer changes as the program runs out).
    travel_to Time.utc(2026, 11, 22, 12) do
      { "custom_sticker" => [ 30, 60, 120, 180, 240, 300 ], "tshirt" => [ 30, 60, 120, 180, 240, 300 ], "mechanical_keyboard" => [ 60, 120, 180, 240, 300 ], "headphones" => [ 120, 180, 240, 300 ] }.each do |prize, paces|
        begin_quiz(prize: prize, coding_when: "evening")
        get onboarding_step_path("schedule")
        assert_equal paces, css_select(".slider__stop").map { |li| li["data-minutes"].to_i }, prize
        assert_select "input[type=range][max='#{paces.size - 1}'][step='1']", 1
      end
    end
  end

  test "a person already in never sees the onboarding screens" do
    user = users(:new_user)
    user.update!(onboarded_at: Time.current, onboarding_step: User::ONBOARDING_STEPS)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
    get onboarding_step_path("prize")
    assert_redirected_to dashboard_path
  end
end
