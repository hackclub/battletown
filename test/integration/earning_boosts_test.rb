require "test_helper"
require_relative "../support/merch_helper"

# The dashboard's boost card (the compact streak and free-merch tracks under the coin tag) and their pop-ups (streak, crew, free merch), the Armoury's free-merch line, the onboarding crew step and the
# approval message breakdown, each with its flag on and off. The clock is fixed inside each test (travel_to).
class EarningBoostsTest < ActionDispatch::IntegrationTest
  include MerchHelper

  MID_WEEK = Time.utc(2026, 11, 18, 12) # a Wednesday: week 1 is Friday 13 to Thursday 19 November

  setup do
    Flipper.enable(:earning_boosts) # the flag is off by default; the tests below that want it off say so (see "flag off")
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1), signed_up_on: Date.new(2026, 11, 1), display_name: "Ann Example")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def dashboard(user = @user)
    sign_in_as user
    get dashboard_path
    assert_response :success
  end

  def pop_up(id = "streak-dialog") = css_select("dialog##{id}").first

  def crew_of(*members)
    team = Team.create!(invite_token: Team.new_token, invite_expires_at: 3.days.from_now)
    members.each { |member| TeamMembership.create!(team: team, user: member, joined_at: Time.utc(2026, 11, 2)) }
    team
  end

  # --- the boost card ---

  test "the card sits under the coin tag with the streak track, opens the streak pop-up, and there is no earning plate" do
    travel_to(MID_WEEK) do
      dashboard
      assert_select ".stage__prize-area .boost-card[data-testid=boost-card]", 1
      assert_select ".boost-card button[data-testid=streak-track][data-shop-item-dialog-param=streak-dialog]", 1
      assert_select ".boost-card [data-testid=streak-summary]", /\A0 days \u00b7 \+\d+%\z/, "the days so far and the bonus a day pays today"
      assert_select ".boost-card .track__marker .track__label", 4
      assert_select ".boost-card [data-testid=streak-track] .track__clock", "Start today", "no streak yet: nothing to lose, so no countdown"
      assert_select ".boost-card .track__marker", 4, "the streak's four marked days"
      assert_select ".boost-card [data-testid=merch-track]", 0, "no merch row with the flag off"
      assert_select ".boost-card [data-testid=crew-row]", 0, "no team row with the flag off"
      assert_select "[data-testid=earning-line], .stage__earning", 0, "the earning plate is gone"
      assert_select "dialog#streak-dialog [data-testid=boost-streak]", 1
      assert_select "dialog#crew-dialog", 0, "the team pop-up is behind its flag"
      assert_select "dialog#merch-dialog", 0, "the merch pop-up is behind its flag"
      assert_select "dialog#streak-dialog [data-testid=boost-crew], dialog#streak-dialog [data-testid=boost-merch]", 0, "no pop-up shows another boost"
    end
  end

  test "with merch on, the card has a Free merch row with its own track, opening the merch pop-up" do
    travel_to(MID_WEEK) do
      with_feature(:merch_track) do
        dashboard
        assert_select ".boost-card button[data-testid=merch-track][data-shop-item-dialog-param=merch-dialog]", 1
        assert_select ".boost-card [data-testid=merch-track] .boost-row__title", "Free merch"
        assert_select ".boost-card [data-testid=merch-track] .track__marker", 5
        assert_select ".boost-card [data-testid=merch-track] .track__clock", /\AWeek ends in \d+d \d+h\z/
      end
    end
  end

  # --- the merch group ---

  test "merch at 3 of 5: the days counted, the days left and no claim button" do
    goal_days(@user, 3)
    travel_to(MID_WEEK) do
      with_feature(:merch_track) do
        dashboard
        assert_select "[data-testid=boost-merch] [data-testid=merch-days]", "3"
        assert_select "[data-testid=boost-merch] .track__marker", 5, "one step a goal day needed"
        assert_select "[data-testid=boost-merch] .track__marker.is-reached", 3
        assert_select "[data-testid=boost-merch] .track__fill[data-goal-mark-percent-value='60.0']", 1
        assert_select "[data-testid=boost-merch] .track__clock[data-controller=countdown][data-countdown-ends-at-value][data-countdown-server-now-value]", 1
        assert_select "[data-testid=boost-merch] .track__clock", /Week ends in \d+d \d+h/
        assert_select "[data-testid=boost-merch] .merch-count__rule", /A goal day is a day you code 60 minutes or more/
        assert_select "[data-testid=boost-merch] .merch-day", 0, "the day dots are the track now"
        assert_select "[data-testid=boost-merch] .track__gift", 1, "no art for the week: a plain gift mark at the bar's end, never an emoji"
        assert_select "[data-testid=boost-merch] form[action*='/merch/weeks/']", 0
        assert_select "[data-testid=boost-merch] .merch-item__text strong", "Week 1 sticker"
        assert_select "[data-testid=boost-merch] .boosts__teaser", /Week 2 keychain/
      end
    end
  end

  test "the streak pop-up is a track: a flame badge with the day count, a bar to the ramp's last day, four marked days with their bonus, the time left today" do
    travel_to(MID_WEEK) do
      (1..9).each { |back| add_hours(@user, Date.new(2026, 11, 18) - back, 1200) }
      DailyResult.where(user_id: @user.id).delete_all
      dashboard
      assert_select "#streak-dialog .track__badge--flame [data-testid=streak-days]", "9"
      assert_select "#streak-dialog .track__marker", 4
      assert_select "#streak-dialog .track__marker.is-reached", 2, "days 3 and 7 are reached, 10 and 14 are not"
      bps = Game::Config.current.ramp_bps
      assert_equal [ 3, 7, 10, 14 ].map { |day| "+#{format('%g', bps.fetch(day - 1) / 100.0)}%" }, css_select("#streak-dialog .track__label").map { |node| node.text.strip }, "each pill shows what that day unlocks, one decimal at most"
      assert_equal [ "Day 3", "Day 7", "Day 10", "Day 14" ], css_select("#streak-dialog .track__caption").map { |node| node.text.strip }, "its day in small text under the pill"
      assert_select "#streak-dialog .track__clock[data-controller=countdown][data-countdown-ends-at-value][data-countdown-server-now-value]", 1
      assert_select "#streak-dialog .track__clock", /\A\s*\d+h \d+m left today\z/
      assert_select "#streak-dialog .track__clock.is-urgent", 0, "noon: plenty of time left"
      assert_select "#streak-dialog .track__marker[data-goal-mark-percent-value='25.0']", 1, "evenly spaced: a quarter of the way for the first of four"
      assert_select "#streak-dialog .track__fill[data-goal-mark-percent-value]", 1
      assert_select "#streak-dialog .badge", /freeze/i
    end
  end

  test "no streak pill sits in the gear's row: the streak opens only from the boost card" do
    travel_to(MID_WEEK) do
      dashboard
      assert_select "[data-testid=streak-button], .stage__streak, .stage__gear-row", 0
      assert_select ".stage__gear > details.account-menu", 1
      assert_select "dialog#streak-dialog", 1, "the card's streak row opens the pop-up"
    end
  end

  test "a streak not yet counted turns urgent in the last 3 hours, and once today counts the pill is a calm check with no countdown" do
    travel_to(Time.utc(2026, 11, 18, 22, 30)) do
      (1..9).each { |back| add_hours(@user, Date.new(2026, 11, 18) - back, 1200) }
      DailyResult.where(user_id: @user.id).delete_all
      dashboard
      assert_select ".boost-card [data-testid=streak-track] .track__clock.is-urgent", /Code in 1h 30m/
      assert_select "#streak-dialog .track__clock.is-urgent", /1h 30m left today/

      add_hours(@user, Date.new(2026, 11, 18), 1200)
      get dashboard_path
      assert_select ".boost-card [data-testid=streak-track] .track__clock--done", "Counted"
      assert_select ".boost-card [data-testid=streak-track] .track__clock[data-controller=countdown]", 0, "nothing to count down once today has counted"
      assert_select "#streak-dialog .track__clock--done", "Today counted"
    end
  end

  test "merch earned but no approved ship: it says so and links to where a ship starts" do
    goal_days(@user, 5)
    verified!(@user)
    travel_to(MID_WEEK) do
      with_feature(:merch_track) do
        dashboard
        assert_select "[data-testid=boost-merch] .merch-status--needs_ship", 1
        assert_select "[data-testid=boost-merch] .merch-message", /Ship a project and get it approved/
        assert_select "[data-testid=boost-merch] a[href='#{dashboard_path}']", "Ship a project"
        assert_select "[data-testid=boost-merch] form[action*='/merch/weeks/']", 0
      end
    end
  end

  test "merch earned but not verified: it says so and links to the verify page" do
    goal_days(@user, 5)
    approved_ship!(@user)
    @user.update_columns(verification_status: "needs_submission")
    travel_to(MID_WEEK) do
      with_feature(:merch_track) do
        dashboard
        assert_select "[data-testid=boost-merch] .merch-status--needs_verification", 1
        assert_select "[data-testid=boost-merch] a[href='#{ShopHelper::VERIFY_URL}']", 1
        assert_select "[data-testid=boost-merch] form[action*='/merch/weeks/']", 0
      end
    end
  end

  test "merch earned and clear to claim: the claim button shows, and the line says to claim it" do
    goal_days(@user, 5)
    verified!(@user)
    approved_ship!(@user)
    travel_to(MID_WEEK) do
      with_feature(:merch_track) do
        dashboard
        assert_select "[data-testid=boost-merch] form[action^='#{merch_claim_path(starts_on: WEEK_START.iso8601)}'] button", "Claim this reward"
        assert_select ".boost-card [data-testid=merch-track].has-news", 1
      end
    end
  end

  test "the next week's teaser is gone when there is no next item" do
    travel_to(Time.utc(2026, 12, 4, 12)) do # week 4 begins today and is the last item in the list
      with_feature(:merch_track) do
        dashboard
        assert_select "[data-testid=boost-merch] .boosts__teaser", 0
      end
    end
  end

  test "the Armoury has a small Free merch line linking to the merch page, only with the flag on" do
    travel_to(MID_WEEK) do
      sign_in_as @user
      get shop_path
      assert_select "[data-testid=shop-free-merch]", 0
      with_feature(:merch_track) do
        get shop_path
        assert_select "[data-testid=shop-free-merch] a[href='#{merch_path}']", 1
      end
    end
  end

  # --- the team group ---

  test "no crew: the offer, a Start a team button, and no members" do
    travel_to(MID_WEEK) do
      with_feature(:team) do
        dashboard
        assert_select "[data-testid=boost-crew] .boosts__big", "Earn +5% on days a teammate codes too"
        assert_select "[data-testid=boost-crew] a[data-testid=crew-start][href='#{new_crew_invite_path}']", text: "Start a team"
        assert_select "[data-testid=boost-crew] .boosts__members", 0
      end
    end
  end

  test "in a team where nobody has coded: not unlocked, one Invite someone button to the team page, no raw link, and no nudge" do
    mate = users(:new_user)
    crew_of(@user, mate)
    travel_to(MID_WEEK) do
      with_feature(:team) do
        dashboard
        assert_select "[data-testid=boost-crew] .boosts__big", "+5% not unlocked yet"
        assert_select "[data-testid=boost-crew] .boosts__member", 2
        assert_select "[data-testid=boost-crew] a[data-testid=crew-invite][href='#{new_crew_invite_path}']", text: "Invite someone", count: 1
        assert_select "[data-testid=boost-crew] input, [data-testid=boost-crew] [data-controller=clipboard]", 0, "the raw link and its copy button are gone"
        assert_select "dialog#crew-dialog [data-testid=boost-streak], dialog#crew-dialog [data-testid=boost-merch]", 0
        assert_select "[data-testid=boost-crew] .boosts__nudge", 0
      end
    end
  end

  test "you coded and no teammate has: the nudge; a teammate coded too: today's bonus is unlocked, shown as a yes or no and never minutes" do
    mate = users(:new_user)
    mate.update_columns(display_name: "Ben Example", profile_name: "Benny", created_at: Time.utc(2026, 11, 1), signed_up_on: Date.new(2026, 11, 1))
    crew_of(@user, mate)
    travel_to(MID_WEEK) do
      with_feature(:team) do
        add_hours(@user, Date.new(2026, 11, 18), 1200)
        dashboard
        assert_select "[data-testid=boost-crew] .boosts__nudge", /nudge a teammate to unlock \+5%/
        assert_select ".boost-card [data-testid=crew-row] .track__clock--muted", /locked/

        add_hours(mate, Date.new(2026, 11, 18), 2400)
        get dashboard_path
        assert_select "[data-testid=boost-crew] .boosts__big", "+5% unlocked today"
        assert_select "[data-testid=boost-crew] .boosts__member.is-coded", 2
        assert_select "[data-testid=boost-crew] .boosts__member", text: /Benny\s*coded today/
        assert_no_match(/Ben Example/, css_select("[data-testid=boost-crew]").to_s, "a teammate is shown by the name other players see, never the real name")
        assert_select ".boost-card [data-testid=crew-row] .track__clock:not(.track__clock--muted)", /\+5% today/
        assert_no_match(/\b40 min|2400/, css_select("[data-testid=boost-crew]").to_s, "no minutes about a teammate")
      end
    end
  end

  test "a full team says so and offers no invite link" do
    members = [ @user ] + Array.new(Teams::Config.current.max_size - 1) { build_user(created_on: Date.new(2026, 11, 1)) }
    crew_of(*members)
    travel_to(MID_WEEK) do
      with_feature(:team) do
        dashboard
        assert_select "[data-testid=boost-crew]", /Your team is full/
        assert_select "[data-testid=boost-crew] [data-testid=crew-invite]", 0
      end
    end
  end

  test "the team group and the card's team row leave the team out with the flag off, even for someone in a team" do
    crew_of(@user, users(:new_user))
    travel_to(MID_WEEK) do
      dashboard
      assert_select "[data-testid=boost-crew]", 0
      assert_no_match(/team/i, css_select(".boost-card").to_s)
    end
  end

  # --- the onboarding crew step ---

  def onboarding_player
    user = users(:new_user)
    user.update!(onboarding_step: 6, prize_key: "tshirt", heard_about: "A friend", onboarded_at: nil)
    HackatimeConnection.create!(user: user, hackatime_uid: "8181", access_token: "t" * 20, scopes: "profile read", connected_at: Time.current) if user.hackatime_connection.nil?
    sign_in_as user
    user
  end

  test "the team step does not exist while the flag is off: the flow goes from the last question to the end" do
    assert_equal "celebrate", Onboarding::Flow.next_key("found", {}, signed_in: true)
    onboarding_player
    get onboarding_step_path("crew")
    assert_redirected_to onboarding_step_path("celebrate")
  end

  test "with the flag on the team step comes after the last question, and skipping it moves on without a team" do
    with_feature(:team) do
      assert_equal "crew", Onboarding::Flow.next_key("found", {}, signed_in: true)
      user = onboarding_player
      get onboarding_step_path("crew")
      assert_response :success
      assert_select "h1", "Code with a friend?"
      assert_select ".option-row input[name=crew_action]", 3 # the same option rows as every other question
      assert_select ".option-row", text: "Start a team"
      assert_select ".option-row", text: "I have a team link"
      assert_select ".option-row", text: "Not now"
      assert_select "input[name=crew_link]", 0, "the link box opens only after picking I have a team link"
      patch onboarding_step_path("crew"), params: { crew_action: "skip" }
      assert_redirected_to onboarding_step_path("celebrate")
      assert_not TeamMembership.exists?(user_id: user.id)
    end
  end

  test "in onboarding, a team whose link has expired still knows where to ask for a fresh one" do
    with_feature(:team) do
      user = onboarding_player
      patch onboarding_step_path("crew"), params: { crew_action: "create" }
      team = TeamMembership.find_by(user_id: user.id).team
      team.update!(invite_expires_at: 1.day.ago)
      get onboarding_step_path("crew", invite: 1)
      assert_response :success
      assert_select ".crew-invite[data-controller=team-invite][data-team-invite-link-url-value=?]", link_crew_invites_path
      post link_crew_invites_path, as: :json
      assert_response :success
      assert_match(%r{/team/join/|#{team.reload.invite_token}}, response.parsed_body["url"])
    end
  end

  test "starting a team in onboarding makes one and stays to invite people: the team's link with Copy, then Continue moves on" do
    with_feature(:team) do
      user = onboarding_player
      patch onboarding_step_path("crew"), params: { crew_action: "create" }
      assert_redirected_to onboarding_step_path("crew", invite: 1)
      assert TeamMembership.exists?(user_id: user.id)
      team = TeamMembership.find_by(user_id: user.id).team
      follow_redirect!
      assert_response :success
      assert_select "h1", "Invite your team"
      assert_select ".crew-invite[data-controller=team-invite][data-team-invite-general-link-value=?]", team_join_url(team.invite_token)
      assert_select ".crew-invite__copy", "Copy"
      assert_select ".crew-invite__plus", Teams::Config.current.max_size - 1
      patch onboarding_step_path("crew"), params: { crew_action: "done" }
      assert_redirected_to onboarding_step_path("celebrate")
      get onboarding_step_path("crew")
      assert_redirected_to onboarding_step_path("celebrate"), "once past it, someone in a team is not asked again"
    end
  end

  test "I have a team link opens a box on the same step; a pasted link asks that team to let you in and moves on, and a bad one says so" do
    with_feature(:team) do
      founder = users(:onboarded)
      team = Teams::Crew.create!(user: founder)
      user = onboarding_player
      patch onboarding_step_path("crew"), params: { crew_action: "join" }
      assert_response :success
      assert_select "input[name=crew_link]", 1
      assert_select "button", "Ask to join"
      patch onboarding_step_path("crew"), params: { crew_action: "join", crew_link: "https://example.com/team/join/nope-not-a-real-token" }
      assert_response :unprocessable_content
      assert_select "#crew-link-error", /does not work/
      assert_select "[role=alert]", 1, "the error is said once"
      patch onboarding_step_path("crew"), params: { crew_action: "join", crew_link: " http://www.example.com/team/join/#{team.invite_token} " }
      assert_redirected_to onboarding_step_path("celebrate")
      assert TeamJoinRequest.pending.exists?(team_id: team.id, user_id: user.id), "a request a teammate accepts, not a seat"
      assert_not TeamMembership.exists?(user_id: user.id, team_id: team.id)
    end
  end

  test "someone already in a team is not asked" do
    with_feature(:team) do
      user = onboarding_player
      crew_of(user)
      get onboarding_step_path("crew")
      assert_redirected_to onboarding_step_path("celebrate")
    end
  end

  # --- the approval message ---

  test "the approval message breaks the coins into base, streak and crew lines, and says when the team bonus is still to come" do
    @user.update_columns(slack_id: "UANN0000001")
    ship = approved_ship!(@user)
    Coins::Ledger.credit(user: @user, amount: 40, kind: "ship_approval", idempotency_key: "t:base", reference: ship, created_by: "test")
    Coins::Ledger.credit(user: @user, amount: 8, kind: "streak_bonus", idempotency_key: "t:streak", reference: ship, created_by: "test")
    row = Notifications::Outbox.enqueue(user: @user, kind: "ship_approved", subject_id: ship.id, key: "t:n", now: MID_WEEK)
    text = Notifications::Message.build(row, @user)
    assert_includes text, "you earned 48 coins! That is 40 base + 8 streak bonus."
    assert_no_match(/team bonus/, text, "flag off: no word about the team")

    with_feature(:team) do
      crew_of(@user, users(:new_user))
      assert_includes Notifications::Message.build(row, @user), "Your team bonus is paid once your days have settled."
      Coins::Ledger.credit(user: @user, amount: 3, kind: "team_bonus", idempotency_key: "t:crew", reference: ship, created_by: "test")
      TeamPayout.create!(user: @user, ship: ship, team_id: TeamMembership.find_by!(user_id: @user.id).team_id, coins: 3, matched_days: 1)
      paid = Notifications::Message.build(row, @user)
      assert_includes paid, "you earned 51 coins! That is 40 base + 8 streak bonus + 3 team bonus."
      assert_no_match(/paid once/, paid)
    end
    assert_equal 48, ship.coin_breakdown[:total], "total keeps its meaning: base plus streak bonus"
  end

  # --- flag `earning_boosts` off (the default): the dashboard and the messages are the old ones ---

  test "flag off: no boost card, streak button, streak pop-up or flame, the old streak chip stays, and the approval message has one total" do
    Flipper.disable(:earning_boosts)
    assert_not Features.enabled?(:earning_boosts), "ships off"
    travel_to MID_WEEK do
      dashboard do
        assert_select "[data-testid=boost-card], .boost-card", 0
        assert_select "[data-testid=streak-button], .stage__streak, .stage__gear-row", 0
        assert_select "dialog#streak-dialog, dialog#crew-dialog, dialog#merch-dialog", 0
        assert_select ".goal-streak-mark__flame, .goal-streak-mark--flame", 0
        assert_select ".stage__prize-area--boosts", 0
        assert_select ".stage__gear", 1
      end
    end
    @user.update_columns(slack_id: "UANN0000001")
    ship = approved_ship!(@user)
    Coins::Ledger.credit(user: @user, amount: 40, kind: "ship_approval", idempotency_key: "t:base", reference: ship, created_by: "test")
    Coins::Ledger.credit(user: @user, amount: 8, kind: "streak_bonus", idempotency_key: "t:streak", reference: ship, created_by: "test")
    Coins::Ledger.credit(user: @user, amount: 3, kind: "team_bonus", idempotency_key: "t:crew", reference: ship, created_by: "test")
    row = Notifications::Outbox.enqueue(user: @user, kind: "ship_approved", subject_id: ship.id, key: "t:n", now: MID_WEEK)
    text = Notifications::Message.build(row, @user)
    assert_includes text, "you earned 48 coins!"
    assert_no_match(/That is|team bonus|streak bonus/, text)
    values = Notifications::Email::Content.build(row, @user)
    assert_equal 48, values[:coins]
    assert_nil values[:lines]
    assert_equal false, values[:crew_pending]
  end

  test "flag on: the boost card shows, the header has no streak button, and the old chip is gone" do
    travel_to MID_WEEK do
      dashboard do
        assert_select ".boost-card[data-testid=boost-card]", 1
        assert_select "[data-testid=streak-button]", 0
        assert_select "dialog#streak-dialog", 1
        assert_select "[data-testid=streak-multiplier]", 0
      end
    end
  end
end
