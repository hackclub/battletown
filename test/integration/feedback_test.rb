require "test_helper"
require_relative "../support/admin_sign_in"

# GET and POST /feedback: the feedback page a player can open any time (flag `nps` only). Every branch of FeedbackController: the flag,
# signed out (and the way back after signing in), not onboarded, staff and test accounts, the question only while a prompt is due, the
# errors next to their fields, the thank-you, sending again later the same day, the throttle and the gear menu and footer items.
class FeedbackTest < ActionDispatch::IntegrationTest
  include AdminSignIn

  setup do
    @user = users(:onboarded) # onboarded 2026-11-10: the first ask is long due
    Flipper.enable(:nps)
  end

  def sign_in_as(user, return_to: nil)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club", params: (return_to ? { return_to: return_to } : {})
    follow_redirect!
  end

  def send_feedback(**answer) = post(feedback_path, params: { nps: answer })

  # Answered Orpheus an hour ago: no prompt is due for three days.
  def answered_recently!(user = @user) = NpsState.for_user(user).update!(last_answered_at: 1.hour.ago)

  def score_question = css_select("fieldset#feedback_score")

  # --- the flag ---

  test "with nps off the page and its send are a plain 404, even with nps_prompt on, and nothing is stored" do
    sign_in_as @user
    Flipper.enable(:nps_prompt)
    without_feature(:nps) do
      get feedback_path
      assert_response :not_found
      send_feedback(improve: "Faster pages.")
      assert_response :not_found
    end
    assert_equal 0, NpsResponse.count
  end

  test "the page does not need nps_prompt: it works while Orpheus is off" do
    Flipper.disable(:nps_prompt)
    sign_in_as @user
    get feedback_path
    assert_response :success
    assert_select "h1", "Give feedback"
    send_feedback(score: "8", improve: "Faster pages.")
    assert_redirected_to dashboard_path
    assert_equal [ [ 8, "Faster pages." ] ], NpsResponse.pluck(:score, :improve)
  end

  # --- who can open it ---

  test "signed out: home with the sign-in alert, whose Sign in button comes back to /feedback" do
    get feedback_path
    assert_redirected_to root_path
    follow_redirect!
    assert_select ".toast[data-category='error']", text: /Sign up with Hack Club to continue/
    assert_select ".toast[data-category='error'] form[action='/auth/hack_club'] input[name=return_to][value='/feedback']", 1
    assert_select ".toast", count: 1, message: "the return path is page data, never a message of its own"

    sign_in_as @user, return_to: "/feedback"
    assert_redirected_to feedback_path
    follow_redirect!
    assert_response :success
    assert_select "h1", "Give feedback"
  end

  test "a signed-out send changes nothing and goes home too" do
    send_feedback(improve: "Faster pages.")
    assert_redirected_to root_path
    assert_equal 0, NpsResponse.count
  end

  test "SignInReturn lets /feedback through, and only as a plain path" do
    assert_equal "/feedback", SignInReturn.path("/feedback")
    assert_nil SignInReturn.path("/feedback?x=1")
    assert_nil SignInReturn.path("//feedback")
  end

  test "someone who has not finished onboarding goes to onboarding, like every other player page" do
    sign_in_as users(:new_user)
    get feedback_path
    assert_redirected_to onboarding_path
    send_feedback(improve: "Faster pages.")
    assert_redirected_to onboarding_path
    assert_equal 0, NpsResponse.count
  end

  test "a simulated player sees the page with a note that nothing is recorded, and sending records nothing" do
    person = User.create!(hca_uid: "sim!feedback", onboarded_at: Time.utc(2026, 11, 1))
    sign_in_as person
    get feedback_path
    assert_response :success
    assert_select ".feedback__note[role=note]", text: /staff or test account, so what you send here is not recorded/
    assert_equal 1, score_question.size
    assert_select "textarea#feedback_doing_well"

    send_feedback(score: "9", doing_well: "The bosses.")
    assert_redirected_to dashboard_path
    assert_equal FeedbackController::THANKS_NOT_RECORDED, flash[:notice]
    assert_equal 0, NpsResponse.count
    assert_nil NpsState.find_by(user_id: person.id), "not even a cadence row"
  end

  test "staff see the same note and record nothing" do
    as_admin(@user)
    get feedback_path
    assert_select ".feedback__note", text: /not recorded/
    send_feedback(improve: "Faster pages.")
    assert_equal 0, NpsResponse.count
  end

  # --- the form ---

  test "the 1 to 10 question is on the page, required, as ten labelled radio buttons, beside the two boxes" do
    sign_in_as @user
    get feedback_path
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "fieldset#feedback_score legend", text: /#{Regexp.escape(Nps::Copy::QUESTION)}/
    assert_select "fieldset#feedback_score input[type=radio][name='nps[score]']", 10
    assert_select "fieldset#feedback_score legend", text: /required/
    assert_select "fieldset#feedback_score label", text: /\A\s*10\s*\z/
    assert_select "#feedback_score_hint", text: "1 = Not likely, 10 = Very likely"
    assert_select "label[for=feedback_doing_well]", "What are we doing well?"
    assert_select "label[for=feedback_improve]", "How can we improve?"
    assert_select "textarea#feedback_doing_well[maxlength='#{NpsResponse::TEXT_MAX}'][name='nps[doing_well]']"
    assert_select "textarea#feedback_improve[maxlength='#{NpsResponse::TEXT_MAX}'][name='nps[improve]']"
    assert_select "form[action='/feedback'][method=post] button[type=submit]", "Send feedback"
    assert_select ".feedback__note", 0, "a player's answer is recorded: no note"
  end

  test "someone who gave a score recently gets the question too: a score is always needed" do
    answered_recently!
    sign_in_as @user
    get feedback_path
    assert_equal 1, score_question.size
    assert_select "textarea#feedback_doing_well"
    assert_select "textarea#feedback_improve"
  end

  test "the page never carries Orpheus (it asks the question itself)" do
    Flipper.enable(:nps_prompt)
    sign_in_as @user
    get feedback_path
    assert_select ".nps-ask", 0
  end

  # --- sending ---

  test "a score and text while a prompt is due: one entry from the link, the clock restarts, and it's back to the dashboard with thanks" do
    sign_in_as @user
    send_feedback(score: "9", doing_well: "The bosses.", improve: "Faster pages.")
    assert_redirected_to dashboard_path
    assert_response :see_other
    row = NpsResponse.sole
    assert_equal [ @user.id, 9, "link", "The bosses.", "Faster pages." ], [ row.user_id, row.score, row.source, row.doing_well, row.improve ]
    assert_in_delta Time.current, NpsState.find_by!(user_id: @user.id).last_answered_at, 2

    assert_equal FeedbackController::THANKS, flash[:notice]
    follow_redirect!
    assert_not_includes response.body, "Faster pages.", "the text is never put back on a page or in the flash"

    get feedback_path
    assert_select "form[action='/feedback']", 1, "coming back is the form again"
    assert_select "footer", 0, "the feedback page has no footer"
    assert_equal 1, score_question.size, "a score is needed every time"
  end

  test "with no prompt due a score is still needed: it is the day's newest score and the clock restarts" do
    answered_recently!
    before = NpsState.find_by!(user_id: @user.id).last_answered_at
    sign_in_as @user
    send_feedback(score: "3", improve: "More quests.")
    assert_redirected_to dashboard_path
    assert_equal [ [ 3, "link", "More quests." ] ], NpsResponse.pluck(:score, :source, :improve)
    assert_operator NpsState.find_by!(user_id: @user.id).last_answered_at, :>, before + 30.minutes
  end

  test "sending again later the same day adds the text to the day's entry and the newest score wins" do
    answered_recently!
    sign_in_as @user
    send_feedback(score: "7", improve: "More quests.")
    send_feedback(score: "9", doing_well: "The art.", improve: "Dark mode.")
    row = NpsResponse.sole
    assert_equal [ 9, "The art.", "More quests. / Dark mode." ], [ row.score, row.doing_well, row.improve ]
  end

  # --- errors, next to their fields ---

  test "nothing filled in: the error is on the question, linked from the summary" do
    sign_in_as @user
    send_feedback(doing_well: "  ", improve: "")
    assert_response :unprocessable_content
    assert_select ".error-summary[role=alert] a[href='#feedback_score_1']", Nps::Feedback::SCORE_MESSAGE
    assert_select "fieldset#feedback_score.field--invalid #feedback_score_error", Nps::Feedback::SCORE_MESSAGE
    assert_equal 0, NpsResponse.count
  end

  test "a score with no text is refused, says why next to the first box, and keeps the picked score" do
    sign_in_as @user
    send_feedback(score: "8", doing_well: "", improve: " ")
    assert_response :unprocessable_content
    assert_select ".error-summary[role=alert] a[href='#feedback_doing_well']", Nps::Feedback::TEXT_REQUIRED_MESSAGE
    assert_select "#feedback_doing_well_error", Nps::Feedback::TEXT_REQUIRED_MESSAGE
    assert_select "input#feedback_score_8[checked]", 1
    assert_equal 0, NpsResponse.count
    send_feedback(score: "8", improve: "More bosses.")
    assert_redirected_to dashboard_path
    assert_equal [ [ 8, "More bosses." ] ], NpsResponse.pluck(:score, :improve)
  end

  test "text with no score is refused next to the question, whether or not a prompt is due, and the text stays in its box" do
    [ false, true ].each do |recent|
      answered_recently! if recent
      sign_in_as @user
      send_feedback(improve: "More quests.")
      assert_response :unprocessable_content
      assert_select "#feedback_score_error", Nps::Feedback::SCORE_MESSAGE
      assert_select "textarea#feedback_improve", "More quests."
      assert_equal 0, NpsResponse.count
    end
  end

  test "a score that is not 1 to 10 is refused next to the question, and what was typed stays in the boxes" do
    sign_in_as @user
    send_feedback(score: "11", improve: "Faster pages.")
    assert_response :unprocessable_content
    assert_select "#feedback_score_error", Nps::Submit::SCORE_MESSAGE
    assert_select "textarea#feedback_improve", "Faster pages."
    assert_equal 0, NpsResponse.count
  end

  test "an answer over 300 characters is refused next to that box only" do
    answered_recently!
    sign_in_as @user
    send_feedback(score: "8", doing_well: "Fine.", improve: "x" * (NpsResponse::TEXT_MAX + 1))
    assert_response :unprocessable_content
    assert_select "#feedback_improve_error", Nps::Submit::TEXT_MESSAGE
    assert_select "#feedback_doing_well_error", 0
    assert_select "textarea#feedback_doing_well", "Fine."
    assert_equal 0, NpsResponse.count
  end

  test "a box that is full for the day is refused next to that box, and nothing of the answer is saved" do
    answered_recently!
    NpsResponse.create!(user: @user, source: "link", answered_at: 1.minute.ago, prompt_window_date: Date.current, improve: "y" * 1900)
    sign_in_as @user
    send_feedback(score: "8", doing_well: "The art.", improve: "z" * 200)
    assert_response :unprocessable_content
    assert_select "#feedback_improve_error", Nps::DayEntry::FULL_MESSAGE
    assert_select "#feedback_doing_well_error", 0
    assert_nil NpsResponse.sole.doing_well
  end

  # --- the throttle ---

  test "the send is throttled per person and per address, like the prompt" do
    names = Rack::Attack.throttles.keys
    assert_includes names, "feedback/user"
    assert_includes names, "feedback/ip"
    answered_recently!
    sign_in_as @user
    freeze_throttle_window
    Rack::Attack.enabled = true
    begin
      11.times { |n| post feedback_path, params: { nps: { improve: "Idea #{n}." } }, headers: { "REMOTE_ADDR" => "10.9.8.6" } }
      assert_response :too_many_requests
    ensure
      Rack::Attack.enabled = false
      Rack::Attack.cache.store.clear
    end
  end

  # --- the gear menu ---

  test "the gear menu offers Give feedback to a player while nps is on, and not to staff or with the flag off" do
    sign_in_as @user
    get dashboard_path
    assert_select ".account-menu a.account-menu__item[href='/feedback'][role=menuitem]", "Give feedback"
    get shop_path
    assert_select ".account-menu a[href='/feedback']", "Give feedback"

    without_feature(:nps) do
      get dashboard_path
      assert_select ".account-menu a[href='/feedback']", 0
    end

    as_admin(@user)
    get dashboard_path
    assert_select ".account-menu a[href='/feedback']", 0
  end

  test "the footer offers Give feedback too, on the pages with no gear menu, to players only while nps is on" do
    sign_in_as @user
    get settings_path
    assert_select "footer nav[aria-label='Your account'] a[href='/feedback']", "Give feedback"

    without_feature(:nps) do
      get settings_path
      assert_select "footer a[href='/feedback']", 0
    end

    as_admin(@user)
    get settings_path
    assert_select "footer a[href='/feedback']", 0
  end

  test "a send from the page stores the visit of the session, and a later send the same day leaves it" do
    sign_in_as @user
    get feedback_path, headers: browser_headers("Referer" => "https://slack.com/")
    visit = AnalyticsVisit.find_by!(visit_key: session[:av])
    post feedback_path, params: { nps: { score: "8", improve: "Faster pages." } }, headers: browser_headers
    assert_equal visit.id, NpsResponse.sole.analytics_visit_id

    post feedback_path, params: { nps: { score: "9", doing_well: "The bosses." } }, headers: browser_headers
    assert_equal visit.id, NpsResponse.sole.analytics_visit_id
  end
end
