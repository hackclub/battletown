require "test_helper"
require_relative "../support/coins_helper"
require_relative "../support/bosses_helper"

# The invite pop-up's server side (flag `team`): the pop-up with the team's link, and the link making a request someone in the team accepts (in the app, or
# from the page the Slack DM links to), and a full team blocking both.
class CrewInvitesTest < ActionDispatch::IntegrationTest
  include CoinsHelper
  include BossesHelper

  setup do
    OmniAuth.config.test_mode = true
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    Flipper.enable(:team)
    @ann = users(:onboarded)
    @ann.update_columns(display_name: "Ann Example", profile_name: "Annie", slack_id: "UANN00000001")
    @ben = onboarded_user("Ben Builder", "UBEN00000002")
    @cat = onboarded_user("Cat Coder", "UCAT00000003")
    @dan = onboarded_user("Dan Dev", "UDAN00000004")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
  end

  def onboarded_user(name, slack_id)
    user = build_user
    user.update_columns(profile_name: name, slack_id: slack_id, onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4, display_name: name)
    user
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def switch_to(user)
    delete logout_path
    sign_in_as(user)
  end

  def json = JSON.parse(response.body)

  test "the pop-up and the link need a signed-in, onboarded person and the flag" do
    get new_crew_invite_path
    assert_redirected_to root_path
    sign_in_as @ann
    Flipper.disable(:team)
    get new_crew_invite_path
    assert_response :not_found
    post link_crew_invites_path, as: :json
    assert_response :not_found
  end

  # --- the pop-up ---

  test "the pop-up is the reference layout: title, the one bonus row, and the link with its Copy button" do
    team = Teams::Crew.create!(user: @ann)
    sign_in_as @ann
    get new_crew_invite_path
    assert_response :success
    assert_select "h2.crew-invite__title", "Invite your team"
    assert_select ".crew-invite__art"
    assert_no_match(/How it works|Share your link|They ask to join, and you accept/, response.body)
    assert_select "ul[aria-label='What the team earns'] .crew-invite__step", 1
    assert_select ".crew-invite__step-text strong", "+5%"
    assert_match(/Earn.*on days you and a teammate both code/m, response.body)
    assert_no_match(/You both earn/, response.body)
    assert_select ".crew-invite__label", text: "Your invite link:"
    link = team_join_url(team.invite_token)
    assert_select ".crew-invite__url", text: link
    assert_select "button.crew-invite__copy", text: "Copy"
    assert_select "[data-team-invite-general-link-value=?]", link
  end

  test "with no crew yet the pop-up opens without starting one, and the link is asked for by the page" do
    sign_in_as @ann
    get new_crew_invite_path
    assert_response :success
    assert_select "button.crew-invite__copy:not([disabled])", text: "Get link"
    assert_select "[data-team-invite-start-value=?]", "true"
    assert_select "[data-team-invite-target=expiry]", "Getting a link starts your team."
    assert_select "[data-team-invite-link-url-value=?]", link_crew_invites_path
    assert_equal 0, Team.count, "opening the pop-up starts nothing"
  end

  test "the pop-up and the link's answer say when the link expires" do
    sign_in_as @ann
    post link_crew_invites_path, as: :json
    assert_equal "This link expires in 3 days.", json["expires"]
    travel 49.hours do
      get new_crew_invite_path
      assert_select "[data-team-invite-target=expiry]", "This link expires in about 23 hours."
    end
  end

  test "a link that does not work says how long links last" do
    sign_in_as @ben
    get team_join_path("a" * 16)
    assert_response :not_found
    assert_match(/Invite links work for 3 days\./, response.body)
  end

  # --- the link kept through sign-in ---

  test "a signed-out visitor who opens a link lands back on it after signing in, once" do
    team = Teams::Crew.create!(user: @ann)
    get team_join_path(team.invite_token)
    assert_redirected_to root_path
    assert_equal "Sign up with Hack Club to join your friend's team.", flash[:alert]

    sign_in_as @ben
    get dashboard_path
    assert_redirected_to team_join_path(team.invite_token)
    follow_redirect!
    assert_select "h1", "Ask to join Annie's team?"
    assert_equal 0, TeamJoinRequest.count, "nothing is asked for by itself"

    get dashboard_path
    assert_response :success
  end

  test "a new player keeps the link through onboarding, which does not offer to start a team" do
    team = Teams::Crew.create!(user: @ann)
    get team_join_path(team.invite_token)
    newcomer = onboarded_user("New Person", "UNEW00000009")
    newcomer.update_columns(onboarded_at: nil, onboarding_step: 0)
    sign_in_as newcomer
    get onboarding_step_path("crew")
    assert_not_includes response.body, "Start a team"

    newcomer.update_columns(onboarded_at: Time.current)
    get dashboard_path
    assert_redirected_to team_join_path(team.invite_token)
  end

  test "a signed-in player who is still onboarding comes back to the link once they are done" do
    team = Teams::Crew.create!(user: @ann)
    newcomer = onboarded_user("New Person", "UNEW00000009")
    newcomer.update_columns(onboarded_at: nil)
    sign_in_as newcomer
    get team_join_path(team.invite_token)
    assert_redirected_to onboarding_path
    newcomer.update_columns(onboarded_at: Time.current)
    get dashboard_path
    assert_redirected_to team_join_path(team.invite_token)
  end

  test "there is no search, no personal invite and no message button any more" do
    sign_in_as @ann
    get new_crew_invite_path
    assert_select "input[role=combobox]", 0
    assert_no_match(/Slack DM|Who do you want to invite/, response.body)
    assert_raises(ActionController::RoutingError) { Rails.application.routes.recognize_path("/team/invites/search") }
    assert_raises(ActionController::RoutingError) { Rails.application.routes.recognize_path("/team/invite/#{"a" * 16}") }
  end

  test "a full team shows no notice and no invite link, only the list with its pill" do
    team = Teams::Crew.create!(user: @ann)
    (Teams::Config.current.max_size - 1).times { Teams::Crew.join!(user: build_user, token: team.invite_token) }
    sign_in_as @ann
    get new_crew_invite_path
    assert_no_match(/Your team is full/, response.body)
    assert_select ".crew-invite__copy", 0
    assert_select ".badge", text: "5 of 5 people"
    assert_select "form[action=?] button[title=?]", leave_team_path, "Leave team"
  end

  test "leaving asks to confirm, and only mentions a wait when other people are in the team" do
    team = Teams::Crew.create!(user: @ann)
    sign_in_as @ann
    get new_crew_invite_path
    assert_select "form[action=?][data-turbo-confirm=?]", leave_team_path, "Leave this team?"

    Teams::Crew.join!(user: @ben, token: team.invite_token)
    get new_crew_invite_path
    assert_select "form[action=?][data-turbo-confirm=?]", leave_team_path, "Leave this team? You can join another one after 24 hours."
  end

  # --- the general link ---

  test "the copy link button gives the team's general link, starting the team when there is none" do
    sign_in_as @ann
    post link_crew_invites_path, as: :json
    assert_response :success
    team = Team.sole
    assert_equal team_join_url(team.invite_token), json["url"]
    post link_crew_invites_path, as: :json
    assert_equal team_join_url(team.invite_token), json["url"], "the same link again, not a new team"
    assert_equal 1, Team.count
  end

  test "opening the general link and pressing the button makes a request and tells the founder by Slack" do
    team = Teams::Crew.create!(user: @ann)
    switch_to @ben
    assert_difference -> { Notification.where(kind: "crew_join_request").count }, 1 do
      post team_join_path(team.invite_token)
    end
    assert_redirected_to team_join_path(team.invite_token)
    assert_equal 1, team.memberships.count
    request = TeamJoinRequest.sole
    assert_equal [ team.id, @ben.id, "pending" ], [ request.team_id, request.user_id, request.status ]
    assert_equal @ann.id, Notification.find_by(kind: "crew_join_request").user_id

    assert_no_difference -> { TeamJoinRequest.count + Notification.count } do
      post team_join_path(team.invite_token)
    end
    follow_redirect!
    assert_select "h1", "Waiting for Annie to accept you"
  end

  test "the Slack message names who asked and has a See your team button to the dashboard with the team pop-up open" do
    team = Teams::Crew.create!(user: @ann)
    Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    row = Notification.find_by!(kind: "crew_join_request")
    text = Notifications::Message.build(row, @ann)
    assert_includes text, "Ben Builder would like to join your Battletown team"
    assert_no_match(%r{https?://}, text)
    assert_equal "http://localhost:3000/dashboard?crew=1", Notifications::Message.content(row, @ann).blocks.last[:elements].last[:url]
    Teams::Invites.pending_requests_for(@ann).first.update!(status: "declined")
    assert_nil Notifications::Message.build(row, @ann), "an answered request sends nothing"
  end

  test "the pop-up lists who asked with Accept and Decline, and the section is gone when nobody did" do
    team = Teams::Crew.create!(user: @ann)
    sign_in_as @ann
    get new_crew_invite_path
    assert_select ".crew-invite__request", 0
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    get new_crew_invite_path
    assert_no_match(/People who asked to join/, response.body)
    assert_select ".crew-invite__label", text: "Your team:", count: 1
    assert_select ".crew-invite__steps[aria-labelledby=crew-invite-people] > li", 2, "the member, then the person who asked, in one list"
    assert_select ".crew-invite__steps[aria-labelledby=crew-invite-people] > li:last-child.crew-invite__request", text: /Ben Builder\s*asked to join/
    assert_select ".crew-invite__request form[action='#{team_request_path(request.decision_token)}']", 2
    assert_select ".crew-invite__request input[name=decision][value=accept], .crew-invite__request input[name=decision][value=decline]", 2
  end

  test "a member accepts a request in the pop-up and the person joins" do
    team = Teams::Crew.create!(user: @ann)
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    sign_in_as @ann
    patch team_request_path(request.decision_token), params: { decision: "accept" }
    assert_redirected_to new_crew_invite_path
    follow_redirect!
    assert_match(/Ben Builder joined your team/, response.body)
    assert_select "[data-modal-target=changed]", 1
    assert_select ".crew-invite__request", 0
    assert_equal [ @ann.id, @ben.id ].sort, team.memberships.pluck(:user_id).sort
    assert_equal [ "accepted", @ann.id ], [ request.reload.status, request.decided_by_id ]
  end

  test "a member declines a request in the pop-up and the person does not join" do
    team = Teams::Crew.create!(user: @ann)
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    sign_in_as @ann
    patch team_request_path(request.decision_token), params: { decision: "decline" }
    assert_redirected_to new_crew_invite_path
    follow_redirect!
    assert_match(/You declined Ben Builder/, response.body)
    assert_equal 1, team.memberships.count
    assert_equal "declined", request.reload.status
    assert_select ".crew-invite__request", 0
  end

  test "an old request address sends a member to the dashboard with the pop-up open, and any member can answer, the first answer wins" do
    team = Teams::Crew.create!(user: @ann)
    Teams::Crew.join!(user: @cat, token: team.invite_token)
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    switch_to @cat
    get team_request_path(request.decision_token)
    assert_redirected_to dashboard_path(crew: 1)
    assert_equal 2, team.memberships.count, "just opening the address answers nothing"
    patch team_request_path(request.decision_token), params: { decision: "accept" }
    assert_equal 3, team.memberships.count
    patch team_request_path(request.decision_token), params: { decision: "decline" }
    follow_redirect!
    assert_match(/already answered/, response.body)
    assert_equal 3, team.memberships.count, "the first answer wins"
  end

  test "the request address is a plain 404 for anyone outside the team and for a bad or expired token" do
    team = Teams::Crew.create!(user: @ann)
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    switch_to @cat
    get team_request_path(request.decision_token)
    assert_response :not_found
    patch team_request_path(request.decision_token), params: { decision: "accept" }
    assert_response :not_found
    switch_to @ben
    get team_request_path(request.decision_token)
    assert_response :not_found, "the person asking cannot answer their own request"
    switch_to @ann
    get team_request_path("not-a-real-token")
    assert_response :not_found
    token = request.decision_token
    travel_to(Teams::Config.current.request_ttl_seconds.seconds.from_now + 1.day) do
      get team_request_path(token)
      assert_response :not_found
    end
    assert_equal 1, team.memberships.count
  end

  test "accepting into a full team is refused with the reason" do
    team = Teams::Crew.create!(user: @ann)
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    (Teams::Config.current.max_size - 1).times { Teams::Crew.join!(user: build_user, token: team.invite_token) }
    sign_in_as @ann
    patch team_request_path(request.decision_token), params: { decision: "accept" }
    assert_redirected_to new_crew_invite_path
    follow_redirect!
    assert_match(/team is full/, response.body)
    assert_equal "pending", request.reload.status
    assert_equal Teams::Config.current.max_size, team.memberships.count
  end

  test "asking to join a full team is refused" do
    team = Teams::Crew.create!(user: @ann)
    (Teams::Config.current.max_size - 1).times { Teams::Crew.join!(user: build_user, token: team.invite_token) }
    switch_to @ben
    post team_join_path(team.invite_token)
    assert_response :unprocessable_content
    assert_match(/full/, response.body)
    assert_equal 0, TeamJoinRequest.count
  end

  test "a person can only have a few requests open at once" do
    limit = Teams::Config.current.open_requests_per_person
    teams = Array.new(limit + 1) { Teams::Crew.create!(user: build_user) }
    teams.first(limit).each { |team| Teams::Invites.request_join!(user: @ben, token: team.invite_token) }
    assert_raises(Teams::Invites::TooMany) { Teams::Invites.request_join!(user: @ben, token: teams.last.invite_token) }
  end

  test "joining one team withdraws the person's other open requests" do
    first = Teams::Crew.create!(user: @ann)
    second = Teams::Crew.create!(user: @cat)
    mine = Teams::Invites.request_join!(user: @ben, token: first.invite_token)
    other = Teams::Invites.request_join!(user: @ben, token: second.invite_token)
    Teams::Invites.decide!(request: mine, by: @ann, accept: true)
    assert_equal "declined", other.reload.status
  end

  test "with the flag off the new routes are 404s" do
    team = Teams::Crew.create!(user: @ann)
    request = Teams::Invites.request_join!(user: @cat, token: team.invite_token)
    Flipper.disable(:team)
    sign_in_as @ann
    { get: [ new_crew_invite_path, "/team/requests/#{request.decision_token}" ],
      post: [ link_crew_invites_path ], patch: [ "/team/requests/#{request.decision_token}" ] }.each do |verb, paths|
      paths.each do |path|
        send(verb, path)
        assert_response :not_found, "#{verb.upcase} #{path} must be a 404 while the flag is off"
      end
    end
  end

  # --- the stage ---

  test "the dashboard ground shows empty team slots beside you while the flag is on and the team has room" do
    make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000) unless Boss.live.exists?
    Flipper.disable(:team)
    sign_in_as @ann
    get dashboard_path
    assert_select ".stage__slot", 0
    assert_select "#crew-invite-dialog", 0

    Flipper.enable(:team)
    get dashboard_path
    assert_select "a.stage__slot[href='#{new_crew_invite_path}'][data-turbo-frame=crew_invite]", 1, "no crew yet: one + slot, however many places are open"
    assert_select "#crew-invite-dialog"

    team = Teams::Crew.create!(user: @ann)
    (Teams::Config.current.max_size - 2).times { Teams::Crew.join!(user: build_user, token: team.invite_token) }
    get dashboard_path
    assert_select ".stage__slot", 1, "one place left, one slot"
    Teams::Crew.join!(user: build_user, token: team.invite_token)
    get dashboard_path
    assert_select ".stage__slot", 0
  end

  test "your team stands beside you first, a teammate who has not coded dimmed, then the + places, then everybody else" do
    boss = make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000)
    team = Teams::Crew.create!(user: @ann)
    mate = build_user
    Teams::Crew.join!(user: mate, token: team.invite_token)
    sign_in_as @ann
    get dashboard_path
    assert_select ".stage__crowd .stage__fan--p0", 1
    assert_select ".stage__crowd .stage__fan--c1.stage__fan--rest a[data-crew]", 1, "the teammate who has not coded is there, at rest, and opens the pop-up"
    assert_select ".stage__fan--c2", 1, "the first + place comes right after the team"
    assert_select "li.stage__slot-item", 1
    assert_select ".stage__fan--c1.stage__fan--rest", text: /has not coded in the last day yet/
    assert boss
  end

  test "a teammate who coded but was left out of the twelve (a busy day) says what they coded and is not dimmed" do
    make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000)
    team = Teams::Crew.create!(user: @ann)
    mate = build_user
    Teams::Crew.join!(user: mate, token: team.invite_token)
    now = Time.current
    HourEntry.create!(user: mate, local_date: now.utc.to_date, seconds: 1920, source: "manual", note: "test", idempotency_key: SecureRandom.hex(8), recorded_at: now - 1.hour)
    13.times do |index|
      busy = build_user
      HourEntry.create!(user: busy, local_date: now.utc.to_date, seconds: 3600 + (index * 600), source: "manual", note: "test", idempotency_key: SecureRandom.hex(8), recorded_at: now - 1.hour)
    end
    sign_in_as @ann
    get dashboard_path
    assert_select ".stage__crowd .stage__fan--c1", 1
    assert_select ".stage__fan--c1.stage__fan--rest", 0, "they coded 32 minutes: not at rest"
    assert_select ".stage__fan--c1 [aria-label=?]", "Your team: #{mate.public_name}: coded about 30 min in the last day."
    assert_no_match(/has not coded in the last day yet/, response.body)
  end

  test "a teammate who coded less than 15 minutes is at rest, with the words for what they did" do
    make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000)
    team = Teams::Crew.create!(user: @ann)
    mate = build_user
    Teams::Crew.join!(user: mate, token: team.invite_token)
    now = Time.current
    HourEntry.create!(user: mate, local_date: now.utc.to_date, seconds: 600, source: "manual", note: "test", idempotency_key: SecureRandom.hex(8), recorded_at: now - 1.hour)
    13.times do |index|
      busy = build_user
      HourEntry.create!(user: busy, local_date: now.utc.to_date, seconds: 3600 + (index * 600), source: "manual", note: "test", idempotency_key: SecureRandom.hex(8), recorded_at: now - 1.hour)
    end
    sign_in_as @ann
    get dashboard_path
    assert_select ".stage__fan--c1.stage__fan--rest", 1
    assert_select ".stage__fan--c1 [aria-label=?]", "Your team: #{mate.public_name}: coded about 10 min in the last day."
  end

  test "a full team of five stands beside you on four places, with no + places" do
    make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000)
    team = Teams::Crew.create!(user: @ann)
    (Teams::Config.current.max_size - 1).times { Teams::Crew.join!(user: build_user, token: team.invite_token) }
    sign_in_as @ann
    get dashboard_path
    assert_select ".stage__crowd .stage__fan--c1, .stage__crowd .stage__fan--c2, .stage__crowd .stage__fan--c3, .stage__crowd .stage__fan--c4", 4
    assert_select ".stage__slot", 0
    assert_select ".stage__crowd a[data-crew]", 5
  end
end
