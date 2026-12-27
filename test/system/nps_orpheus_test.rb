require "application_system_test_case"

# Orpheus's pop-up in a real browser: a score never goes alone (Amber, 2026-12-14). Send with both boxes empty says why and sends nothing,
# closing the pop-up (the X or Escape) sends nothing and goes back to the numbers, and Send with text in one box records the answer. The
# markup and the server side are covered by test/integration/nps_orpheus_pages_test.rb and test/integration/nps_responses_test.rb.
class NpsOrpheusSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:onboarded) # onboarded 2026-11-10: the first ask is long due
    Flipper.enable(:nps)
    Flipper.enable(:nps_prompt)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def pick(score)
    within(".nps-scale") { click_button score.to_s }
    assert_selector "dialog.nps-sheet[open]"
  end

  test "a score needs text: an empty Send and every way of closing send nothing, Send with one box filled records the answer" do
    sign_in_through_alert
    assert_selector ".nps-ask:not([hidden]) .nps-scale__box", count: 10, wait: 10

    pick(8)
    within("dialog.nps-sheet") do
      assert_no_text(/optional/i)
      fill_in "What are we doing well?", with: "   "
      click_button "Send"
      assert_selector ".nps-sheet__error", text: Nps::Submit::FEEDBACK_MESSAGE
    end
    assert_selector "dialog.nps-sheet[open]"
    wait_until("focus on the first box") { page.evaluate_script("document.activeElement.id") == "nps_orpheus_doing_well" }

    find(".nps-sheet__head .shop-sheet__close").click
    assert_no_selector "dialog.nps-sheet[open]"
    assert_selector ".nps-scale__box", count: 10 # back to the numbers
    pick(8)
    find("dialog.nps-sheet").send_keys(:escape)
    assert_no_selector "dialog.nps-sheet[open]"
    assert_equal 0, NpsResponse.count, "nothing was sent"

    pick(9)
    within("dialog.nps-sheet") do
      fill_in "How can we improve?", with: "More quests."
      click_button "Send"
    end
    assert_selector ".nps-bubble__thanks", text: Nps::Copy["thanks"], wait: 10
    wait_until("the answer is saved") { NpsResponse.count == 1 }
    row = NpsResponse.sole
    assert_equal [ 9, nil, "More quests." ], [ row.score, row.doing_well, row.improve ]
  end
end
