require "test_helper"
require_relative "../support/coins_helper"
require_relative "../support/bosses_helper"

# The invite pop-up's server side and the two kinds of link (flag `team`): suggestions as you type, a personal invite only its invitee can use, the
# crew's general link that makes a request someone in the crew accepts (in the app, or from the page the Slack DM links to), and a full crew blocking both.
class CrewInvitesTest < ActionDispatch::IntegrationTest
  include CoinsHelper
  include BossesHelper

  setup do
    OmniAuth.config.test_mode = true
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    Flipper.enable(:team)
    @ann = users(:onboarded)
    @ann.update_columns(display_name: "Ann Example", slack_id: "UANN00000001")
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

  def personal_invite_for(invitee, inviter: @ann)
    Teams::Invites.invite!(inviter: inviter, invitee: invitee)
  end

  # --- suggestions ---

  test "search suggests players by name as you type, never yourself, crew members or people with no Slack account" do
    sign_in_as @ann
    get search_crew_invites_path, params: { q: "bu" }
    assert_response :success
    assert_equal [ "Ben Builder" ], json.map { |result| result["name"] }
    assert_equal [ @ben.public_slug ], json.map { |result| result["slug"] }
    assert_no_match(/#{@ben.id}\b.*id/, response.body) # a result carries the profile address, never a row number
    assert_equal %w[slug name initial tone avatar_url], json.first.keys

    get search_crew_invites_path, params: { q: "Ann" }
    assert_equal [], json, "you are not suggested to yourself"

    Teams::Crew.create!(user: @cat)
    get search_crew_invites_path, params: { q: "Cat" }
    assert_equal [], json, "someone already in a crew cannot join another"

    @dan.update_columns(slack_id: nil)
    get search_crew_invites_path, params: { q: "Dan" }
    assert_equal [], json

    get search_crew_invites_path, params: { q: "B" }
    assert_equal [], json, "one letter is not a search"
  end

  test "search treats wildcards as plain text" do
    sign_in_as @ann
    get search_crew_invites_path, params: { q: "%%" }
    assert_equal [], json
  end

  test "search and the pop-up need a signed-in, onboarded person and the flag" do
    get search_crew_invites_path, params: { q: "Ben" }
    assert_redirected_to root_path
    sign_in_as @ann
    Flipper.disable(:team)
    get search_crew_invites_path, params: { q: "Ben" }
    assert_response :not_found
    get new_crew_invite_path
    assert_response :not_found
    post crew_invites_path, params: { slug: @ben.public_slug }
    assert_response :not_found
  end

  # --- the pop-up ---

  test "the pop-up has the bonus line, the search box with its combobox roles and the copy link button" do
    sign_in_as @ann
    get new_crew_invite_path
    assert_response :success
    assert_match(/You both earn \+5% on days you both code\./, response.body)
    assert_select "label[for=crew-invite-search]", "Who do you want to invite?"
    assert_select "input#crew-invite-search[role=combobox][aria-controls=crew-invite-list][aria-expanded=false]"
    assert_select "ul#crew-invite-list[role=listbox]"
    assert_select "button", text: "Copy message & open Slack DM"
    assert_select "button", text: "Copy link"
    assert_equal 0, Team.count, "opening the pop-up starts nothing"
  end

  test "the pop-up says so when the crew is full" do
    team = Teams::Crew.create!(user: @ann)
    (Teams::Config.current.max_size - 1).times { Teams::Crew.join!(user: build_user, token: team.invite_token) }
    sign_in_as @ann
    get new_crew_invite_path
    assert_match(/Your crew is full/, response.body)
    assert_select "input#crew-invite-search", 0
  end

  # --- a personal invite ---

  test "picking someone makes a personal invite and answers with the message, their link and their Slack profile" do
    sign_in_as @ann
    assert_difference -> { TeamInvite.count }, 1 do
      post crew_invites_path, params: { slug: @ben.public_slug }, as: :json
    end
    assert_response :success
    invite = TeamInvite.last
    assert_equal [ @ann.id, @ben.id ], [ invite.inviter_id, invite.invitee_id ]
    assert_equal [ @ann.id ], Team.find(invite.team_id).memberships.pluck(:user_id), "the first invite starts the inviter's crew"
    assert_equal team_invite_url(invite.token), json["link"]
    assert_includes json["message"], team_invite_url(invite.token), "the message carries the personal link"
    assert_includes json["message"], "Ben"
    assert_includes json["message"], "+5%"
    assert_equal "https://hackclub.enterprise.slack.com/team/UBEN00000002", json["slack_url"]
    assert_in_delta Teams::Config.current.personal_invite_ttl_seconds.seconds.from_now.to_f, invite.expires_at.to_f, 5

    assert_no_difference -> { TeamInvite.count } do
      post crew_invites_path, params: { slug: @ben.public_slug }, as: :json
    end
    assert_equal team_invite_url(invite.token), json["link"], "asking again for the same person gives the same link"
  end

  test "you cannot invite yourself, someone in a crew, or an unknown person" do
    sign_in_as @ann
    post crew_invites_path, params: { slug: @ann.public_slug }, as: :json
    assert_response :unprocessable_content
    assert_match(/yourself/, json["error"])
    Teams::Crew.create!(user: @ben)
    post crew_invites_path, params: { slug: @ben.public_slug }, as: :json
    assert_match(/already in a crew/, json["error"])
    post crew_invites_path, params: { slug: "nobody-here" }, as: :json
    assert_response :not_found
    assert_equal 0, TeamInvite.count
  end

  test "a full crew makes no more personal invites" do
    team = Teams::Crew.create!(user: @ann)
    (Teams::Config.current.max_size - 1).times { Teams::Crew.join!(user: build_user, token: team.invite_token) }
    sign_in_as @ann
    post crew_invites_path, params: { slug: @ben.public_slug }, as: :json
    assert_response :unprocessable_content
    assert_match(/full/, json["error"])
  end

  test "personal invites are limited per hour" do
    Teams::Crew.create!(user: @ann)
    limit = Teams::Config.current.invites_per_hour
    people = Array.new(limit + 1) { |n| onboarded_user("Person #{n}", "UPERSON#{n.to_s.rjust(4, '0')}") }
    people.first(limit).each { |person| Teams::Invites.invite!(inviter: @ann, invitee: person) }
    error = assert_raises(Teams::Invites::TooMany) { Teams::Invites.invite!(inviter: @ann, invitee: people.last) }
    assert_match(/lot of invites/, error.message)
  end

  test "only the invitee can join with a personal invite, and it joins at once" do
    invite = personal_invite_for(@ben)
    switch_to @cat
    get team_invite_path(invite.token)
    assert_response :forbidden
    assert_select "h1", "This invite is for someone else"
    assert_no_match(/Ann Example|Ben Builder/, response.body, "the page names nobody")
    post team_invite_path(invite.token)
    assert_response :forbidden
    assert_equal 1, invite.team.memberships.count
    assert invite.reload.active?, "someone else trying it does not use it up"

    switch_to @ben
    get team_invite_path(invite.token)
    assert_response :success
    assert_select "h1", "Ann Example invited you to their crew"
    post team_invite_path(invite.token)
    assert_redirected_to team_path
    assert_equal [ @ann.id, @ben.id ].sort, invite.team.memberships.pluck(:user_id).sort
    assert_not_nil invite.reload.accepted_at
    assert_equal 0, TeamJoinRequest.count, "no approval for a personal invite"
  end

  test "an expired, used or unknown personal invite is the plain 404" do
    invite = personal_invite_for(@ben)
    switch_to @ben
    [ "x" * 16, "Z" * 24 ].each do |token|
      get team_invite_path(token)
      assert_response :not_found
    end
    invite.update_columns(expires_at: 1.minute.ago)
    get team_invite_path(invite.token)
    assert_response :not_found
    post team_invite_path(invite.token)
    assert_response :not_found
    assert_equal 1, invite.team.memberships.count

    fresh = Teams::Invites.invite!(inviter: @ann, invitee: @ben)
    post team_invite_path(fresh.token)
    assert_redirected_to team_path
    delete leave_team_path
    get team_invite_path(fresh.token)
    assert_response :not_found, "a used invite does not work a second time"
  end

  test "a personal invite to a crew that filled up meanwhile is refused with the reason" do
    invite = personal_invite_for(@ben)
    (Teams::Config.current.max_size - 1).times { Teams::Crew.join!(user: build_user, token: invite.team.invite_token) }
    switch_to @ben
    get team_invite_path(invite.token)
    assert_match(/This crew is full/, response.body)
    post team_invite_path(invite.token)
    assert_response :unprocessable_content
    assert_equal Teams::Config.current.max_size, invite.team.memberships.count
  end

  test "someone who is already in a crew cannot use a personal invite" do
    invite = personal_invite_for(@ben)
    Teams::Crew.create!(user: @ben)
    switch_to @ben
    post team_invite_path(invite.token)
    assert_response :unprocessable_content
    assert_match(/already in a crew/, response.body)
  end

  # --- the general link ---

  test "the copy link button gives the crew's general link, starting the crew when there is none" do
    sign_in_as @ann
    post link_crew_invites_path, as: :json
    assert_response :success
    team = Team.sole
    assert_equal team_join_url(team.invite_token), json["url"]
    post link_crew_invites_path, as: :json
    assert_equal team_join_url(team.invite_token), json["url"], "the same link again, not a new crew"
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
    assert_select "h1", "Waiting for Ann Example to accept you"
  end

  test "the Slack message names who asked and links to the confirm page" do
    team = Teams::Crew.create!(user: @ann)
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    row = Notification.find_by!(kind: "crew_join_request")
    text = Notifications::Message.build(row, @ann)
    assert_includes text, "Ben Builder would like to join your Battletown crew"
    assert_includes text, "/team/requests/#{request.decision_token}"
    request.update!(status: "declined")
    assert_nil Notifications::Message.build(row, @ann), "an answered request sends nothing"
  end

  test "a member accepts a request in the crew page and the person joins" do
    team = Teams::Crew.create!(user: @ann)
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    sign_in_as @ann
    get team_path
    assert_select ".team__requests", text: /Ben Builder/
    patch team_request_path(request.decision_token), params: { decision: "accept" }
    assert_redirected_to team_path
    assert_equal [ @ann.id, @ben.id ].sort, team.memberships.pluck(:user_id).sort
    assert_equal [ "accepted", @ann.id ], [ request.reload.status, request.decided_by_id ]
  end

  test "a member declines a request and the person does not join" do
    team = Teams::Crew.create!(user: @ann)
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    sign_in_as @ann
    patch team_request_path(request.decision_token), params: { decision: "decline" }
    assert_redirected_to team_path
    assert_equal 1, team.memberships.count
    assert_equal "declined", request.reload.status
    get team_path
    assert_select ".team__requests", 0
  end

  test "the page the Slack link opens shows who asked and accepts on the button, for any member of the crew" do
    team = Teams::Crew.create!(user: @ann)
    Teams::Crew.join!(user: @cat, token: team.invite_token)
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    switch_to @cat
    get team_request_path(request.decision_token)
    assert_response :success
    assert_select "h1", "Ben Builder would like to join your crew"
    assert_equal 2, team.memberships.count, "just opening the link answers nothing"
    patch team_request_path(request.decision_token), params: { decision: "accept" }
    assert_equal 3, team.memberships.count
    get team_request_path(request.decision_token)
    assert_match(/already answered/, response.body)
    patch team_request_path(request.decision_token), params: { decision: "decline" }
    assert_equal 3, team.memberships.count, "the first answer wins"
  end

  test "the confirm page is a plain 404 for anyone outside the crew and for a bad or expired link" do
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

  test "accepting into a full crew is refused with the reason" do
    team = Teams::Crew.create!(user: @ann)
    request = Teams::Invites.request_join!(user: @ben, token: team.invite_token)
    (Teams::Config.current.max_size - 1).times { Teams::Crew.join!(user: build_user, token: team.invite_token) }
    sign_in_as @ann
    patch team_request_path(request.decision_token), params: { decision: "accept" }
    assert_redirected_to team_path
    follow_redirect!
    assert_match(/crew is full/, response.body)
    assert_equal "pending", request.reload.status
    assert_equal Teams::Config.current.max_size, team.memberships.count
  end

  test "asking to join a full crew is refused" do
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

  test "joining one crew withdraws the person's other open requests" do
    first = Teams::Crew.create!(user: @ann)
    second = Teams::Crew.create!(user: @cat)
    mine = Teams::Invites.request_join!(user: @ben, token: first.invite_token)
    other = Teams::Invites.request_join!(user: @ben, token: second.invite_token)
    Teams::Invites.decide!(request: mine, by: @ann, accept: true)
    assert_equal "declined", other.reload.status
  end

  test "with the flag off the new routes are 404s" do
    team = Teams::Crew.create!(user: @ann)
    invite = personal_invite_for(@ben)
    request = Teams::Invites.request_join!(user: @cat, token: team.invite_token)
    Flipper.disable(:team)
    sign_in_as @ann
    { get: [ new_crew_invite_path, "/team/invite/#{invite.token}", "/team/requests/#{request.decision_token}" ],
      post: [ crew_invites_path, link_crew_invites_path, "/team/invite/#{invite.token}" ], patch: [ "/team/requests/#{request.decision_token}" ] }.each do |verb, paths|
      paths.each do |path|
        send(verb, path)
        assert_response :not_found, "#{verb.upcase} #{path} must be a 404 while the flag is off"
      end
    end
  end

  # --- the stage ---

  test "the dashboard ground shows empty crew slots beside you while the flag is on and the crew has room" do
    make_boss(name: "Gary the Garbage Collector", hp: 100, hp_per_hour_milli: 1_000) unless Boss.live.exists?
    Flipper.disable(:team)
    sign_in_as @ann
    get dashboard_path
    assert_select ".stage__slot", 0
    assert_select "#crew-invite-dialog", 0

    Flipper.enable(:team)
    get dashboard_path
    assert_select "a.stage__slot[href='#{new_crew_invite_path}'][data-turbo-frame=crew_invite]", 2
    assert_select "#crew-invite-dialog"

    team = Teams::Crew.create!(user: @ann)
    (Teams::Config.current.max_size - 2).times { Teams::Crew.join!(user: build_user, token: team.invite_token) }
    get dashboard_path
    assert_select ".stage__slot", 1, "one place left, one slot"
    Teams::Crew.join!(user: build_user, token: team.invite_token)
    get dashboard_path
    assert_select ".stage__slot", 0
  end
end
