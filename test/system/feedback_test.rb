require "application_system_test_case"

# The feedback page in a real browser: a signed-out visitor opens the link, signs in from the alert and comes back to it, answers the 1 to 10
# question and both boxes, sends, and is taken back to the dashboard with a thank-you. The branches and the markup are covered by test/integration/feedback_test.rb.
class FeedbackSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:onboarded) # onboarded 2026-11-10: the first ask is long due, so the page asks the question
    Flipper.enable(:nps)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "the link survives signing in, and sending the form records the day's entry and says thanks" do
    visit feedback_path
    click_sign_in_in_alert
    assert_current_path feedback_path, wait: 10
    assert_selector "h1", text: "Give feedback"

    within "fieldset#feedback_score" do
      find("label.feedback__choice", text: /\A\s*9\s*\z/).click
    end
    assert page.find("#feedback_score_9", visible: :all).checked?
    fill_in "What are we doing well?", with: "The boss fights."
    fill_in "How can we improve?", with: "More quests."
    click_button "Send feedback"

    assert_current_path dashboard_path, wait: 10
    assert_text FeedbackController::THANKS
    row = NpsResponse.sole
    assert_equal [ 9, "link", "The boss fights.", "More quests." ], [ row.score, row.source, row.doing_well, row.improve ]

    visit feedback_path
    assert_selector "label", text: "How can we improve?"
    assert_selector "fieldset#feedback_score" # a score is needed every time
    within("fieldset#feedback_score") { find("label.feedback__choice", text: /\A\s*8\s*\z/).click }
    fill_in "How can we improve?", with: "A dark mode."
    click_button "Send feedback"
    assert_current_path dashboard_path, wait: 10
    assert_equal "More quests. / A dark mode.", NpsResponse.sole.improve
  end

  test "an empty send is refused with the message next to the question, and focus moves to the summary" do
    visit feedback_path
    click_sign_in_in_alert
    assert_current_path feedback_path, wait: 10
    click_button "Send feedback"
    assert_selector "#feedback_score_error", text: Nps::Feedback::SCORE_MESSAGE
    wait_until("focus on the error summary") { page.evaluate_script("document.activeElement.classList.contains('error-summary')") }
    assert_equal 0, NpsResponse.count
  end
end
