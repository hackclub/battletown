require "test_helper"
require_relative "../support/merch_helper"

# The weekly merch track pages, with the flag on and off. The clock is fixed inside each test (travel_to).
class MerchTrackTest < ActionDispatch::IntegrationTest
  include MerchHelper

  MID_WEEK = Time.utc(2026, 11, 16, 12)

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @week = Game::Weeks.starting(WEEK_START)
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1), signed_up_on: Date.new(2026, 11, 1))
    @admin = users(:new_user)
    @admin.update_columns(hca_uid: "ident!merch-admin")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def as_admin
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    sign_in_as @admin
  end

  def earn_week(user = @user, count: 5) = goal_days(user, count)

  # The claim button's path for an event week: the week is named by its Friday.
  def claim_path(week = @week) = merch_claim_path(starts_on: week.starts_on.iso8601)

  # --- flag off: nothing exists ---

  test "with the flag off every merch route is a 404 and nothing is created" do
    earn_week
    verified!(@user)
    approved_ship!(@user)
    travel_to(AFTER_WEEK) do
      sign_in_as @user
      get "/merch"
      assert_response :not_found
      post claim_path
      assert_response :not_found
      assert_equal 0, MerchClaim.count

      as_admin
      get "/admin/merch"
      assert_response :not_found
      patch "/admin/merch/1/fulfill"
      assert_response :not_found
    end
  end

  test "with the flag off the admin dashboard shows nothing about the track" do
    earn_week
    travel_to(AFTER_WEEK) do
      as_admin
      get admin_root_path
      assert_response :success
      assert_no_match(/merch/i, css_select("main").to_s)
    end
  end

  test "routes recognise merch only while the flag is on" do
    without_feature(:merch_track) do
      assert_equal({ controller: "referrals", action: "show", ref: "merch" }, Rails.application.routes.recognize_path("/merch"), "falls through to the referral catch-all, which 404s")
      assert_raises(ActionController::RoutingError) { Rails.application.routes.recognize_path("/admin/merch") }
    end
    with_feature(:merch_track) do
      assert_equal({ controller: "merch", action: "index" }, Rails.application.routes.recognize_path("/merch"))
      assert_equal({ controller: "admin/merch_claims", action: "index" }, Rails.application.routes.recognize_path("/admin/merch"))
    end
  end

  # --- flag on: access ---

  test "signed-out visitors are sent home and cannot claim" do
    with_feature(:merch_track) do
      get "/merch"
      assert_redirected_to root_path
      post claim_path
      assert_redirected_to root_path
      assert_equal 0, MerchClaim.count
    end
  end

  test "people who have not finished onboarding are sent to onboarding" do
    with_feature(:merch_track) do
      sign_in_as users(:new_user)
      get "/merch"
      assert_redirected_to onboarding_path
      post claim_path
      assert_redirected_to onboarding_path
    end
  end

  test "a claim needs the CSRF token" do
    with_feature(:merch_track) do
      earn_week
      verified!(@user)
      approved_ship!(@user)
      sign_in_as @user
      original = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      travel_to(AFTER_WEEK) { post claim_path }
      assert_response :unprocessable_entity
      assert_equal 0, MerchClaim.count
    ensure
      ActionController::Base.allow_forgery_protection = original
    end
  end

  # A stale tab from before the rekey posts a numeric boss id; it must never claim a different week.
  test "the claim route needs the Friday that starts a week of the event: anything else is a 404 and claims nothing" do
    with_feature(:merch_track) do
      earn_week
      verified!(@user)
      approved_ship!(@user)
      boss = make_boss
      travel_to(AFTER_WEEK) do
        sign_in_as @user
        [ "abc", boss.id.to_s, "1", "2026-13-45", "2026-11-14", "2026-11-06", "2026-11-13x" ].each do |value|
          post "/merch/weeks/#{value}/claim"
          assert_response :not_found, value
        end
        assert_equal 0, MerchClaim.count
        post claim_path
        assert_redirected_to merch_path
        assert_equal 1, MerchClaim.count
      end
    end
  end

  # --- flag on: the status of a week (the track page) ---

  test "mid-week a week shows seven dots with text, the count and the item, and no claim button yet" do
    with_feature(:merch_track) do
      earn_week(count: 3)
      travel_to(MID_WEEK) do
        sign_in_as @user
        get merch_path
        assert_response :success
        assert_select "#merch-week-1 h2", "Week 1: Week 1 sticker"
        assert_select "#merch-week-1 .merch-day", 7
        assert_select "#merch-week-1 .merch-day--met", 3
        assert_select "#merch-week-1 .merch-day--pending.is-today", 1
        assert_select "#merch-week-1 .merch-day--future", 3
        assert_select "#merch-week-1 .merch-day .visually-hidden", text: /Friday 13 November: goal met/
        assert_select "#merch-week-1 .merch-day .visually-hidden", text: /Monday 16 November \(today\): still counting/
        assert_select "#merch-week-1 .merch-count strong", "3 of 5 days"
        assert_select "#merch-week-1 .merch-item strong", "Week 1 sticker"
        assert_select "#merch-week-1 .merch-message", /2 more goal days to go, with 4 days left this week/
        assert_select "#merch-week-1 form", 0
      end
    end
  end

  test "an earned reward for an unverified person shows the locked note with the verify link, and no button" do
    with_feature(:merch_track) do
      earn_week
      travel_to(AFTER_WEEK) do
        sign_in_as @user
        get merch_path
        assert_select "#merch-week-1 .merch-count strong", "5 of 5 days"
        assert_select "#merch-week-1 #merch-verify-note .verify-line", /Coins locked until you verify your identity/
        assert_select "#merch-week-1 #merch-verify-note a[href='https://auth.hackclub.com']", 1
        assert_select "#merch-week-1 .merch-status form", 1
        assert_select "#merch-week-1 #merch-verify-note form[action='/auth/hack_club'][method=post] input[name=return_to][value='/merch']", 1
        assert_select "#merch-week-1 #merch-verify-note [data-controller=verify-recheck]", 1, "coming back to the tab re-checks by itself"
        assert_select "#merch-week-1 form[action^='/merch/weeks/']", 0
        @user.update_columns(verification_status: "pending")
        get merch_path
        assert_select "#merch-week-1 #merch-verify-note", /Locked while Hack Club checks your identity/
      end
    end
  end

  test "an earned reward with no approved ship says to ship, and shows no button" do
    with_feature(:merch_track) do
      earn_week
      verified!(@user)
      travel_to(AFTER_WEEK) do
        sign_in_as @user
        get merch_path
        assert_select "#merch-week-1 .merch-message", /Ship a project and get it approved/
        assert_select "#merch-week-1 form", 0
      end
    end
  end

  test "with the eligibility gate on, a verified person who is not eligible, or whose sign-in copy is old, sees why the claim is locked" do
    with_feature(:merch_track) do
      with_feature(:eligibility_gate) do
        earn_week
        approved_ship!(@user)
        verified!(@user)
        travel_to(AFTER_WEEK) do
          sign_in_as @user

          @user.update_columns(ysws_eligible: false, verification_checked_at: Time.current)
          status = MerchTrack::Status.for(@user, @week, now: Time.current)
          assert_equal :not_eligible, status.state
          assert_match(/only available to people who qualify for Hack Club YSWS programs/, status.message)
          assert_not status.can_claim?
          post claim_path
          assert_equal 0, MerchClaim.count
          assert_match(/qualify for Hack Club YSWS programs/, flash[:alert])

          @user.update_columns(ysws_eligible: true, verification_checked_at: 90.days.ago)
          status = MerchTrack::Status.for(@user, @week, now: Time.current)
          assert_equal :needs_recheck, status.state
          assert_match(/Sign in again to refresh your verification/, status.message)
          assert_not status.can_claim?
          post claim_path
          assert_equal 0, MerchClaim.count
        end
      end
    end
  end

  test "a short week says next week is a fresh start" do
    with_feature(:merch_track) do
      earn_week(count: 2)
      (WEEK_START + 2..WEEK_END).each { |date| goal_day(@user, date, met: false) }
      travel_to(AFTER_WEEK) do
        sign_in_as @user
        get merch_path
        assert_select "#merch-week-1 .merch-message", "Next week is a fresh start."
        assert_no_match(/missed it/i, response.body)
      end
    end
  end

  test "claiming from the track page makes one claim, and a second press is a friendly no-op" do
    with_feature(:merch_track) do
      earn_week
      verified!(@user)
      approved_ship!(@user)
      travel_to(AFTER_WEEK) do
        sign_in_as @user
        get merch_path
        assert_select "#merch-week-1 form[action^='#{claim_path}'] button", /Claim this reward/
        post claim_path
        assert_redirected_to merch_path
        follow_redirect!
        assert_select ".toast", /Claimed: Week 1 sticker. The team will message you on Slack to arrange delivery./
        assert_select "#merch-week-1 .merch-message", /Claimed. The team will message you on Slack/
        assert_select "#merch-week-1 form", 0

        post claim_path
        follow_redirect!
        assert_select ".toast", /already claimed/
        assert_equal 1, MerchClaim.where(user_id: @user.id).count
      end
    end
  end

  test "a refused claim goes back with the reason and creates nothing" do
    with_feature(:merch_track) do
      earn_week
      travel_to(AFTER_WEEK) do
        sign_in_as @user
        post claim_path
        assert_redirected_to merch_path
        follow_redirect!
        assert_select ".toast[data-category='error']", /verify your identity with Hack Club/
        assert_equal 0, MerchClaim.count
      end
    end
  end

  # --- flag on: the track page ---

  test "the track page lists all four weeks and the person's status for each" do
    with_feature(:merch_track) do
      earn_week
      verified!(@user)
      approved_ship!(@user)
      travel_to(AFTER_WEEK) do
        sign_in_as @user
        get merch_path
        assert_response :success
        assert_select "h1", "The reward track"
        assert_select ".merch-week", 4
        assert_select "#merch-week-1 h2", "Week 1: Week 1 sticker"
        assert_select "#merch-week-1 .badge", "Ready to claim"
        assert_select "#merch-week-1 form button", /Claim this reward/
        assert_select "#merch-week-2 .badge", "In progress"
        assert_select "#merch-week-3 .badge", "Coming up"
        assert_select "#merch-week-4 .badge", "Coming up"
        assert_select "#merch-week-3 .merch-message", "This week hasn't started yet."
        assert_select "#merch-week-3 .merch-week__dates", "27 Nov to 3 Dec"
        assert_select "#merch-week-4 .merch-week__dates", "4 Dec to 10 Dec"
        assert_select "title", "Reward track - Battletown"

        post claim_path
        assert_redirected_to merch_path
        follow_redirect!
        assert_select "#merch-week-1 .badge", "Claimed"
      end
    end
  end

  test "the panel counts earlier weeks that are still waiting" do
    with_feature(:merch_track) do
      earn_week
      now = Time.utc(2026, 11, 20, 12)
      panel = MerchTrack::Panel.for(@user, today: now.to_date, now: now)
      assert_equal 1, panel.waiting
      assert_equal "1 reward is waiting from earlier weeks.", panel.waiting_text
      assert_equal "Week 2 keychain", panel.status.item.name
    end
  end

  test "the panel shows the calendar week holding today, with no afterglow: the day after a week the new week is shown, bosses or none" do
    with_feature(:merch_track) do
      earn_week
      make_boss(spawned_at: Time.utc(2026, 11, 13))
      assert_equal "Week 1 sticker", MerchTrack::Panel.for(@user, today: Date.new(2026, 11, 19), now: Time.utc(2026, 11, 19, 12)).status.item.name
      assert_equal "Week 2 keychain", MerchTrack::Panel.for(@user, today: Date.new(2026, 11, 20), now: Time.utc(2026, 11, 20, 12)).status.item.name
      assert_nil MerchTrack::Panel.for(@user, today: Date.new(2026, 11, 12), now: Time.utc(2026, 11, 12, 12)), "before the event there is no week to show"
      assert_nil MerchTrack::Panel.for(@user, today: Date.new(2026, 12, 11), now: Time.utc(2026, 12, 11, 12)), "past the list, with after_last_week none"
    end
  end

  test "nothing about another person leaks: the page shows only the signed-in person's claims and no names" do
    with_feature(:merch_track) do
      other = claimant
      other.update_columns(display_name: "Quentin Zed", slack_id: "U0OTHER999")
      travel_to(AFTER_WEEK) { MerchTrack::Claim.call(user: other, week: @week, now: AFTER_WEEK) }
      earn_week
      travel_to(AFTER_WEEK) do
        sign_in_as @user
        get merch_path
        assert_response :success
        assert_select "#merch-week-1 .badge", "Locked for now"
        assert_no_match(/Quentin|U0OTHER999/, response.body)
        get dashboard_path
        assert_no_match(/Quentin|U0OTHER999/, response.body)
      end
    end
  end

  # --- flag on: staff ---

  test "non-admins get a 404 on the staff queue and cannot fulfil or cancel" do
    with_feature(:merch_track) do
      claim = claim_for(@user)
      get "/admin/merch"
      assert_response :not_found
      sign_in_as @user
      get "/admin/merch"
      assert_response :not_found
      patch "/admin/merch/#{claim.id}/fulfill"
      assert_response :not_found
      patch "/admin/merch/#{claim.id}/cancel"
      assert_response :not_found
      assert_predicate claim.reload, :requested?
    end
  end

  test "an admin sees the queue in an admin tool with name, Slack id and verification, and can fulfil and cancel" do
    with_feature(:merch_track) do
      @user.update_columns(slack_id: "U0MERCH123")
      waiting = claim_for(@user)
      cancelled = claim_for(claimant, week: Game::Weeks.starting(WEEK_START + 7))
      as_admin

      get "/admin/merch"
      assert_response :success
      assert_select ".admin-only"
      assert_select "#requested-count", "2"
      assert_select "#merch-claim-#{waiting.id}", /Veteran/
      assert_select "#merch-claim-#{waiting.id}", /U0MERCH123/
      assert_select "#merch-claim-#{waiting.id}", /Identity: verified/
      assert_select "#merch-claim-#{waiting.id} td", "13 Nov to 19 Nov"
      assert_select "#merch-claim-#{cancelled.id} td", "20 Nov to 26 Nov"

      patch "/admin/merch/#{waiting.id}/fulfill"
      assert_redirected_to "/admin/merch"
      assert_predicate waiting.reload, :fulfilled?
      patch "/admin/merch/#{cancelled.id}/cancel"
      assert_predicate cancelled.reload, :cancelled?

      get "/admin/merch", params: { status: "fulfilled" }
      assert_select "#merch-claim-#{waiting.id}"
      assert_select "#merch-claim-#{cancelled.id}", 0
      patch "/admin/merch/#{cancelled.id}/fulfill"
      follow_redirect!
      assert_select ".toast[data-category='error']", /canceled claim can't be fulfilled/
    end
  end

  # An old pod writing mid-deploy leaves week_starts_on empty until the cutover's backfill re-run; the staff queue must still render.
  test "a claim with no week yet (written by an old pod) shows as such in the staff queue instead of breaking the page" do
    with_feature(:merch_track) do
      legacy = claim_for(@user)
      legacy.update_columns(week_starts_on: nil)
      as_admin

      get "/admin/merch"
      assert_response :success
      assert_select "#merch-claim-#{legacy.id} td", "Week not set"
    end
  end

  test "the admin dashboard links to the queue while the flag is on" do
    with_feature(:merch_track) do
      claim_for(@user)
      as_admin
      get admin_root_path
      assert_select "a.admin-tile[href=?]", admin_merch_claims_path(status: "requested"), text: /1\s+Merch claims/
    end
  end

  private

  def claim_for(user, week: @week)
    verified!(user)
    MerchClaim.create!(user: user, week_starts_on: week.starts_on, item_key: "week_1_sticker", item_name: "Week 1 sticker", claimed_at: Time.utc(2026, 11, 20))
  end
end
