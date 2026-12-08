require "test_helper"

# The quiz screens between the prize and the pledge (Onboarding::Flow): generic choice, multi and info pages, their answers kept in the session.
class OnboardingQuizTest < ActionDispatch::IntegrationTest
  def begin_quiz(prize: "tshirt")
    patch onboarding_step_path("age"), params: { user: { age_group: "teen" } }
    patch onboarding_step_path("prize"), params: { user: { prize_key: prize } }
  end

  def answer(step, value) = patch(onboarding_step_path(step), params: { answer: { value: value } })

  test "after the prize the quiz asks whether they have coded a project before" do
    begin_quiz
    assert_redirected_to onboarding_step_path("made")
    follow_redirect!
    assert_select "h1", "Have you coded a project before?"
    assert_select "#onboarding-prize-dock", Prize.find("tshirt").image.present? ? 1 : 0
    answer("made", "few")
    assert_redirected_to onboarding_step_path("coding_when") # a few times: no reassurance screen
  end

  test "a first-timer or someone who has coded once or twice gets the reassurance screen" do
    %w[never little].each do |made|
      reset!
      begin_quiz
      answer("made", made)
      assert_redirected_to onboarding_step_path("support"), made
      follow_redirect!
      assert_select "h1", "You won't be on your own"
      assert_select "form button.btn", /Continue/
      patch onboarding_step_path("support")
      assert_redirected_to onboarding_step_path("coding_when"), made
    end
  end

  test "a single choice sends on its own and an answer outside the options is refused" do
    begin_quiz
    answer("made", "nonsense")
    assert_response :unprocessable_content
    assert_select "p.field__error", /Pick an option/
    get onboarding_step_path("made")
    assert_select "form button.btn", 0
    assert_select "input[type=radio][name='answer[value]']", 4
  end

  test "an answer is restored when they come back to the screen" do
    begin_quiz
    answer("made", "lots")
    get onboarding_step_path("made")
    assert_select "input[type=radio][value=lots][checked]", 1
    assert_select "input[type=radio][checked]", 1
  end

  test "the obstacle question takes several picks, and its answer screen gives every pick a line" do
    begin_quiz
    answer("made", "few")
    reach_quiz_step("stops")
    get onboarding_step_path("stops")
    assert_select "input[type=checkbox][name='answer[values][]']", 5
    patch onboarding_step_path("stops"), params: { answer: { values: [] } }
    assert_response :unprocessable_content
    patch onboarding_step_path("stops"), params: { answer: { values: %w[time lost stuck idea] } }
    assert_redirected_to onboarding_step_path("stops_answer")
    follow_redirect!
    assert_select ".info__pairs li", 4
    assert_select ".info__pairs", /whenever you like/
    assert_select ".info__pairs", /A new boss appears the moment one is defeated/
    assert_select ".info__pairs", /Getting stuck\?/
    assert_select ".info__pairs", /Not sure what to build\?/
    get onboarding_step_path("stops")
    assert_select "input[type=checkbox][checked]", 4
  end

  test "picking nothing-stops-me skips the answer screen" do
    begin_quiz
    answer("made", "few")
    reach_quiz_step("stops")
    patch onboarding_step_path("stops"), params: { answer: { values: %w[none] } }
    assert_redirected_to onboarding_step_path("signup")
  end

  test "someone who has never made a project is not asked what stops them" do
    begin_quiz
    answer("made", "never")
    reach_quiz_step("schedule")
    patch onboarding_step_path("schedule"), params: { user: { coding_day_names: %w[monday], coding_time: "18:00", time_zone: "UTC", pace_minutes: 60 } }
    assert_redirected_to onboarding_step_path("signup")
    get onboarding_step_path("stops")
    assert_redirected_to onboarding_step_path("signup")
  end

  test "restarting from the landing resumes at the first unanswered screen" do
    begin_quiz
    answer("made", "few")
    get onboarding_path
    assert_redirected_to onboarding_step_path("coding_when")
  end

  test "a screen further on cannot be opened before the ones before it" do
    begin_quiz
    get onboarding_step_path("stops_answer")
    assert_redirected_to onboarding_step_path("made")
  end

  test "the pace step offers only paces that finish within the program, for the small and the big prizes" do
    # The paces that finish depend on the days left in the program, so the clock is pinned (the answer changes as the program runs out).
    travel_to Time.utc(2026, 11, 22, 12) do
      { "custom_sticker" => [ 30, 60, 120, 180 ], "tshirt" => [ 30, 60, 120, 180 ], "mechanical_keyboard" => [ 60, 120, 180 ], "headphones" => [ 120, 180 ] }.each do |prize, paces|
        begin_quiz(prize: prize)
        reach_quiz_step("schedule")
        get onboarding_step_path("schedule")
        assert_equal paces, css_select(".slider__stop").map { |li| li["data-minutes"].to_i }, prize
        assert_select "input[type=range][max='#{paces.size - 1}'][step='1']", 1
      end
    end
  end

  test "a person already in never sees the quiz screens" do
    user = users(:new_user)
    user.update!(onboarded_at: Time.current, onboarding_step: User::ONBOARDING_STEPS)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
    get onboarding_step_path("made")
    assert_redirected_to dashboard_path
  end
end
