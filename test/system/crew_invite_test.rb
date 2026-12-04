require "application_system_test_case"
require_relative "../support/bosses_helper"
require_relative "../support/coins_helper"

# The invite pop-up in a real browser (flag `team`): the "+" slot on the ground opens it, it shows the crew's link, and the Copy button copies it and says
# "Copied". The clipboard and window.open are replaced by recorders, so nothing is copied or opened for real.
class CrewInviteSystemTest < ApplicationSystemTestCase
  include BossesHelper
  include CoinsHelper

  RECORDERS = <<~JS.freeze
    window.__copied = []; window.__opened = []; window.__order = [];
    Object.defineProperty(navigator, "clipboard", { configurable: true, value: {
      writeText: (text) => { window.__copied.push(text); window.__order.push("copy"); return Promise.resolve() } } });
    window.open = (...args) => { window.__opened.push(args); window.__order.push("open"); return null };
  JS

  setup do
    Flipper.enable(:team)
    @user = users(:onboarded)
    @user.update!(prize_key: nil, pace_minutes: 120, coding_days: 127, coding_time: "18:00", time_zone: "UTC")
    make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000) unless Boss.live.exists?
    Order.create!(user: @user, prize_key: "signup_sticker", prize_name: "Free sticker", coins: 0, kind: "signup_sticker", idempotency_key: "sys-claim-#{@user.id}")
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit dashboard_path
    click_sign_in_in_alert
    assert_current_path dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())") # the welcome pop-ups open over it
    page.execute_script(RECORDERS)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "the + slot opens the pop-up with the crew link, and Copy copies it and says Copied" do
    assert_selector "a.stage__slot", count: 2
    find("a.stage__slot", match: :first).click
    assert_selector "dialog#crew-invite-dialog[open]"
    assert_selector "h2", text: "Invite your crew"
    assert_text "How it works:"
    assert_text "They ask to join, and you accept"
    assert_text "+5%"
    assert_text "Your invite link:"

    assert_selector ".crew-invite__url-head", text: "/team/join/" # the link was asked for when the pop-up opened (no crew yet), which started one
    team = Team.sole
    assert_equal [ @user.id ], team.memberships.pluck(:user_id)
    click_button "Copy"
    assert_selector "button.crew-invite__copy", text: "Copied"
    copied = page.evaluate_script("window.__copied")
    assert_equal 1, copied.size
    assert_match(%r{/team/join/#{team.invite_token}\z}, copied.first)
    assert_equal [], page.evaluate_script("window.__opened"), "nothing else opens"
    assert_selector "button.crew-invite__copy", text: "Copy", exact_text: true, wait: 4
  end

  test "Escape closes the pop-up" do
    find("a.stage__slot", match: :first).click
    assert_selector "dialog#crew-invite-dialog[open]"
    page.send_keys(:escape)
    assert_no_selector "dialog#crew-invite-dialog[open]"
  end
end
