require "application_system_test_case"

# The boost countdowns (countdown_controller.js: the streak's "Code in 2h 53m", the merch week's "Week ends in 6d 2h") count against the END instant the
# server rendered and the server's own clock, so a page Turbo restores from its cache (the back button) does not restart from the time left when it was
# rendered, and a wrong device clock does not skew them. The pills are built in the page, the same markup DashboardHelper#boost_clock renders (its markup
# is covered by test/integration/earning_boosts_test.rb).
class CountdownSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:onboarded)
    @user.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    sign_in_through_alert
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  # A pill ends `left` seconds after the server's "now", which is `server_ahead` milliseconds ahead of this device's clock and was read `age` milliseconds ago.
  def add_pill(id, left:, server_ahead: 0, age: 0)
    page.execute_script(<<~JS, id, left, server_ahead, age)
      const [id, left, serverAhead, age] = arguments
      const serverNow = Date.now() + serverAhead
      const pill = document.createElement("span")
      pill.id = id
      pill.dataset.controller = "countdown"
      pill.dataset.countdownEndsAtValue = new Date(serverNow + left * 1000).toISOString()
      pill.dataset.countdownServerNowValue = new Date(serverNow - age).toISOString()
      pill.innerHTML = '<span data-countdown-target="time">?</span>'
      document.body.appendChild(pill)
    JS
  end

  test "a pill counts the time left to the end instant" do
    add_pill("fresh", left: 3 * 3600 + 30)
    assert_selector "#fresh [data-countdown-target=time]", text: "3h 0m"
  end

  test "a snapshot restored from the cache shows the time left now, not when it was rendered" do
    add_pill("fresh", left: 3 * 3600 + 30)
    assert_selector "#fresh [data-countdown-target=time]", text: "3h 0m"
    # rendered two hours ago: its own "now" is two hours old, but the end instant is the same, so it must read the same as the fresh one
    add_pill("restored", left: 3 * 3600 + 30, age: 2 * 3600 * 1000)
    assert_selector "#restored [data-countdown-target=time]", text: "3h 0m"
    assert_no_selector "#restored [data-countdown-target=time]", text: "5h"
  end

  test "a wrong device clock does not change the time left" do
    # this device runs ten hours behind the server: the pill still reads the 2 hours the server said were left
    add_pill("behind", left: 2 * 3600 + 30, server_ahead: 10 * 3600 * 1000)
    assert_selector "#behind [data-countdown-target=time]", text: "2h 0m"
  end

  test "a pill past its end stays at zero and the urgent state follows the time left" do
    page.execute_script(<<~JS)
      const pill = document.createElement("span")
      pill.id = "urgent"
      pill.dataset.controller = "countdown"
      pill.dataset.countdownUrgentBelowValue = "10800"
      pill.dataset.countdownEndsAtValue = new Date(Date.now() + 3600 * 1000 + 30000).toISOString()
      pill.dataset.countdownServerNowValue = new Date().toISOString()
      pill.innerHTML = '<span data-countdown-target="time">?</span>'
      document.body.appendChild(pill)
    JS
    assert_selector "#urgent.is-urgent [data-countdown-target=time]", text: "1h 0m"
    add_pill("over", left: -60)
    assert_selector "#over [data-countdown-target=time]", text: "0m"
  end
end
