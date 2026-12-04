require "application_system_test_case"
require_relative "../support/bosses_helper"
require_relative "../support/coins_helper"

# The invite pop-up in a real browser (flag `team`): the "+" slot on the ground opens it, typing suggests people with the keyboard working, picking
# someone shows the one button, and that button copies the ready-made message and opens the person's Slack profile in the same click. The clipboard
# and window.open are replaced by recorders, so nothing is copied or opened for real.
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
    @ben = build_user
    @ben.update_columns(profile_name: "Benji Builder", display_name: "Benji Builder", slack_id: "UBENJI000001", onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @bea = build_user
    @bea.update_columns(profile_name: "Bea Coder", display_name: "Bea Coder", slack_id: "UBEA00000002", onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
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

  test "pick someone, then one click copies the message with their personal link and opens their Slack profile" do
    assert_selector "a.stage__slot", count: 2
    find("a.stage__slot", match: :first).click
    assert_selector "dialog#crew-invite-dialog[open]"
    assert_selector "#crew-invite-search"
    assert_text "You both earn +5% on days you both code."

    field = find("#crew-invite-search")
    field.send_keys("be")
    assert_selector "[role=option]", count: 2
    assert_equal "true", field["aria-expanded"]
    field.send_keys(:down, :down) # Bea Coder, then Benji Builder
    assert_selector "[role=option][aria-selected=true]", text: "Benji Builder"
    field.send_keys(:enter)

    assert_selector ".crew-invite__name", text: "Benji Builder"
    assert_no_selector "button[disabled]", text: "Copy message & open Slack DM"
    assert_equal 1, TeamInvite.count
    invite = TeamInvite.sole
    assert_equal [ @user.id, @ben.id ], [ invite.inviter_id, invite.invitee_id ]

    click_button "Copy message & open Slack DM"
    assert_text "Message copied."
    copied = page.evaluate_script("window.__copied")
    opened = page.evaluate_script("window.__opened")
    assert_equal 1, copied.size
    assert_includes copied.first, "/team/invite/#{invite.token}"
    assert_includes copied.first, "Benji"
    assert_equal "https://hackclub.enterprise.slack.com/team/UBENJI000001", opened.first.first
    assert_equal %w[copy open], page.evaluate_script("window.__order"), "both happen in the one click, the copy first"
  end

  test "Escape closes the suggestions first, and the copy link button gives the crew's general link" do
    find("a.stage__slot", match: :first).click
    field = find("#crew-invite-search")
    field.send_keys("be")
    assert_selector "[role=option]", count: 2
    field.send_keys(:escape)
    assert_no_selector "[role=option]"
    assert_selector "dialog#crew-invite-dialog[open]", wait: 1

    click_button "Copy link"
    assert_text "Link copied."
    team = Team.sole
    copied = page.evaluate_script("window.__copied")
    assert_equal 1, copied.size
    assert_match(%r{/team/join/#{team.invite_token}\z}, copied.first)
  end
end
