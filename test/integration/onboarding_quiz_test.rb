require "test_helper"

# The screens between the prize and the sign-up (Onboarding::Flow). Since 2026-12-08 the only one left is the daily-goal slider.
class OnboardingQuizTest < ActionDispatch::IntegrationTest
  def begin_quiz(prize: "tshirt")
    patch onboarding_step_path("age"), params: { user: { age_group: "teen" } }
    patch onboarding_step_path("prize"), params: { user: { prize_key: prize } }
  end

  test "after the prize comes the daily goal, and after the daily goal the sign-up" do
    begin_quiz
    assert_redirected_to onboarding_step_path("schedule")
    patch onboarding_step_path("schedule"), params: { user: { coding_day_names: %w[monday], coding_time: "18:00", time_zone: "UTC", pace_minutes: 60 } }
    assert_redirected_to onboarding_step_path("signup")
  end

  test "the screens that were taken out send an old tab or bookmark back to the flow" do
    begin_quiz
    %w[made support coding_when stops stops_answer].each do |gone|
      get "/onboarding/#{gone}"
      assert_redirected_to "/onboarding", gone
      patch "/onboarding/#{gone}", params: { answer: { value: "few" } }
      assert_redirected_to "/onboarding", gone
    end
    get onboarding_path
    assert_redirected_to onboarding_step_path("schedule")
  end

  test "a person saved at the old project phase resumes at the daily goal" do
    user = users(:new_user)
    user.update!(onboarding_step: 2)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
    get onboarding_path
    assert_redirected_to onboarding_step_path("schedule")
  end

  test "a screen further on cannot be opened before the ones before it" do
    begin_quiz
    get onboarding_step_path("signup")
    assert_redirected_to onboarding_step_path("schedule")
  end

  test "the pace step offers only paces that finish within the program, for the small and the big prizes" do
    # The paces that finish depend on the days left in the program, so the clock is pinned (the answer changes as the program runs out).
    travel_to Time.utc(2026, 11, 22, 12) do
      { "custom_sticker" => [ 30, 60, 120, 180, 240, 300 ], "tshirt" => [ 30, 60, 120, 180, 240, 300 ], "mechanical_keyboard" => [ 60, 120, 180, 240, 300 ], "headphones" => [ 120, 180, 240, 300 ] }.each do |prize, paces|
        begin_quiz(prize: prize)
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
