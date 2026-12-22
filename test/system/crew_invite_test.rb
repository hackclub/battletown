require "application_system_test_case"
require_relative "../support/bosses_helper"
require_relative "../support/coins_helper"

# The invite pop-up in a real browser (flag `team`): the "+" slot on the ground opens it, it shows the team's link, and the Copy button copies it and says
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

  test "the + slot opens the pop-up with the team link, and Copy copies it and says Copied" do
    assert_selector "a.stage__slot", count: 1
    find("a.stage__slot", match: :first).click
    assert_selector "dialog#crew-invite-dialog[open]"
    assert_selector "h2", text: "Invite your team"
    assert_no_text "How it works:"
    assert_text "+5%"
    assert_text "Your invite link:"

    assert_text "Getting a link starts your team."
    assert_equal 0, Team.count, "opening the pop-up starts no team"
    click_button "Get link"
    assert_selector ".crew-invite__url-head", text: "/team/join/"
    assert_text "This link expires in 3 days."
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

  # The dashboard address the Slack message and every old crew address land on: it opens the pop-up by itself, and a request is answered in it.
  def open_crew_with_request
    team = Teams::Crew.create!(user: @user)
    ben = build_user
    ben.update_columns(profile_name: "Benji Builder", display_name: "Benji Builder", slack_id: "UBENJI000001", onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    request = Teams::Invites.request_join!(user: ben, token: team.invite_token)
    visit dashboard_path(crew: 1)
    page.execute_script("document.querySelectorAll('dialog[open]:not(#crew-invite-dialog)').forEach((dialog) => dialog.close())")
    assert_selector "dialog#crew-invite-dialog[open]"
    assert_selector ".crew-invite__request", text: "asked to join"
    [ team, request, ben ]
  end

  test "dashboard?crew=1 opens the pop-up, and Accept in it adds the person to the team" do
    team, request, _ben = open_crew_with_request
    assert_selector ".crew-invite__request", text: "Benji Builder"
    assert_selector ".badge", text: "1 of 5 people"
    within("#crew-invite-dialog") { click_button "Accept" }
    assert_text "Benji Builder joined your team"
    assert_no_selector ".crew-invite__request"
    assert_selector ".badge", text: "2 of 5 people"
    assert_equal 2, team.memberships.count
    assert_equal "accepted", request.reload.status
  end

  test "Decline in the pop-up leaves the person out" do
    team, request, _ben = open_crew_with_request
    within("#crew-invite-dialog") { click_button "Decline" }
    assert_text "You declined Benji Builder"
    assert_no_selector ".crew-invite__request"
    assert_equal 1, team.memberships.count
    assert_equal "declined", request.reload.status
  end

  test "the close button sits inside the picture with the same inset from its top and right edges" do
    find("a.stage__slot", match: :first).click
    assert_selector "dialog#crew-invite-dialog[open] .crew-invite__title"
    gap = page.evaluate_script(<<~JS)
      (() => {
        const art = document.querySelector("#crew-invite-dialog .crew-invite__art").getBoundingClientRect()
        const close = document.querySelector("#crew-invite-dialog .crew-sheet__close").getBoundingClientRect()
        return { top: close.top - art.top, right: art.right - close.right, bottom: art.bottom - close.bottom, left: close.left - art.left }
      })()
    JS
    assert_operator gap["top"], :>=, 8, "inside the picture, not on its edge"
    assert_operator gap["right"], :>=, 8
    assert_in_delta gap["top"], gap["right"], 1, "the same inset from the top and the right"
  end

  test "a full team has no + places, and your own circle on the ground still opens the pop-up" do
    team = Teams::Crew.create!(user: @user)
    (Teams::Config.current.max_size - 1).times { Teams::Crew.join!(user: build_user, token: team.invite_token) }
    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    assert_no_selector "a.stage__slot"
    assert_selector ".stage__fan--you a.stage__fighter[data-crew][aria-label^='Your team']"
    find(".stage__fan--you a.stage__fighter[data-crew]").click
    assert_selector "dialog#crew-invite-dialog[open]"
    assert_selector ".badge", text: "5 of 5 people"
    assert_no_text "Your team is full"
    assert_selector ".crew-invite__crowd .avatar", count: 5, visible: :all
    assert_no_selector ".crew-invite__crowd .crew-invite__plus"
    assert_selector ".crew-invite__me .crew-invite__leave", visible: :all
  end

  test "the picture shows the real crew: one avatar for each member, then a + for each open place" do
    team = Teams::Crew.create!(user: @user)
    Teams::Crew.join!(user: build_user, token: team.invite_token)
    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    find("a.stage__slot", match: :first).click
    assert_selector "dialog#crew-invite-dialog[open] .crew-invite__art", visible: :all
    assert_selector ".crew-invite__crowd .avatar", count: 2, visible: :all
    assert_selector ".crew-invite__crowd .crew-invite__plus", count: 1, visible: :all
  end

  test "leaving: the Leave button is hidden until you tap your own row, and then it still leaves after the confirmation" do
    team = Teams::Crew.create!(user: @user)
    Teams::Crew.join!(user: build_user, token: team.invite_token)
    visit dashboard_path
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())")
    find("a.stage__slot", match: :first).click
    assert_selector "dialog#crew-invite-dialog[open] .crew-invite__me"
    assert_no_selector ".crew-invite__leave button", visible: true
    find(".crew-invite__self").click
    assert_selector ".crew-invite__leave button", visible: true
    page.accept_confirm { find(".crew-invite__leave button").click }
    assert_no_selector ".crew-invite__me"
    assert_equal 0, TeamMembership.where(user_id: @user.id).count
  end
end
