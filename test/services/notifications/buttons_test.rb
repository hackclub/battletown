require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/coins_helper"

# Every fixed notification that points at a page sends it as a Slack button (never an address in the text), and the team request and link question have
# one-tap answer buttons handled through SlackInteractions (Notifications::ButtonHandler). Nothing reaches Slack: the adapter is fake.
class Notifications::ButtonsTest < ActiveSupport::TestCase
  include NotificationsHelper
  include ShipsTestSupport
  include CoinsHelper

  D = ->(day) { Date.new(2026, 11, day) }
  NOON = Time.utc(2026, 11, 10, 12)
  APP = "https://battletown.example"

  setup do
    @user = create_user
    @project = make_project(@user)
    @reviewer = users(:onboarded)
    @adapter = FakeAdapter.new
    Flipper.enable(:team)
  end

  def queue(kind, subject_id, key: "#{kind}:#{subject_id}") = Notifications::Outbox.enqueue(user: @user, kind: kind, subject_id: subject_id, key: key, now: NOON)

  def content_for(row, user = @user) = with_env("APP_URL" => APP) { Notifications::Message.content(row, user) }
  def buttons(content) = content.blocks.find { |block| block[:type] == "actions" }.fetch(:elements)
  def labeled(content, label) = buttons(content).find { |button| button[:text][:text] == label }

  def assert_button_only(content, label, url, style: "primary")
    button = labeled(content, label)
    assert button, "expected a #{label.inspect} button, got #{buttons(content).map { |b| b[:text][:text] }}"
    assert_equal url, button[:url]
    style ? assert_equal(style, button[:style]) : assert_nil(button[:style])
    assert_no_match(%r{https?://}, content.text, "the text carries no address")
    assert_no_match(/Hack Club Battletown team/, content.text, "no sign-off")
    assert_equal content.text, content.blocks.first[:text][:text]
  end

  def approved_ship
    3.times { |i| code(@user, D[7 + i], 3600) }
    ship = submit_ship(@project)
    Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, reduction_reason: "Fewer hours", now: NOON)
    ship.reload
  end

  test "daily_reminder and returning_nudge have an Open your dashboard button" do
    daily = Notification.create!(user: @user, kind: "daily_reminder", due_at: NOON, scheduled_for: NOON, idempotency_key: "d1", channel: "slack_dm", status: "pending")
    assert_button_only content_for(daily), "Open your dashboard", "#{APP}/dashboard"
  end

  test "ship_reminder and ship_mvp button to the ship form" do
    code(@user, D[7], 5 * 3600)
    code(@user, D[8], 5 * 3600)
    reminder = content_for(queue("ship_reminder", @project.id, key: "r"))
    mvp = content_for(queue("ship_mvp", @project.id, key: "m"))
    assert_button_only reminder, "Ship your project", "#{APP}/projects/#{@project.id}/ships/new"
    assert_button_only mvp, "Ship your first version", "#{APP}/projects/#{@project.id}/ships/new"
    assert_includes reminder.text, "5 hours on Space Farm"
  end

  test "ship_approved buttons to the ship, and a person who must verify also gets a Verify your identity button" do
    ship = approved_ship
    @user.update_columns(verification_status: "needs_submission")
    content = content_for(queue("ship_approved", ship.id))
    assert_button_only content, "See your ship", "#{APP}/ships/#{ship.id}"
    assert_button_only content, "Verify your identity", ShopHelper::VERIFY_URL, style: nil
    assert_includes content.text, "verify your identity with Hack Club."

    @user.update_columns(verification_status: "verified")
    assert_nil labeled(content_for(Notification.find_by!(kind: "ship_approved")), "Verify your identity")
  end

  test "ship_changes_needed and ship_rejected button to the fix form and the ship" do
    code(@user, D[7], 3600)
    ship = submit_ship(@project)
    Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: [ "Make the demo open" ])
    assert_button_only content_for(Notification.find_by!(kind: "ship_changes_needed")), "Fix and ship again", "#{APP}/projects/#{@project.id}/ships/new?from=#{ship.id}"

    code(@user, D[8], 3600)
    other = make_project(@user, name: "Other", hackatime: "other")
    code(@user, D[9], 3600, hackatime: "other")
    second = submit_ship(other)
    Ships::Reject.call(ship: second, reviewer: @reviewer, reason: "The demo does not open")
    content = content_for(Notification.find_by!(kind: "ship_rejected"))
    assert_button_only content, "Read the review", "#{APP}/ships/#{second.id}"
    assert_includes content.text, "The demo does not open."
  end

  test "the template file has no address placeholder and no sign-off left in any text" do
    Notifications::Config.current.templates.each do |kind, template|
      assert_no_match(/\{link\}/, template, kind)
      assert_no_match(/Hack Club Battletown team/, template, kind)
    end
    %w[daily_reminder ship_reminder ship_mvp ship_approved ship_changes_needed ship_rejected returning_nudge order_shipped order_fulfilled order_cancelled order_refunded crew_join_request].each do |kind|
      assert Notifications::Config.current.button_label(kind), "#{kind} has a button label" unless kind == "link_question"
    end
  end

  # --- link question ---

  def suggestion = @suggestion ||= @project.link_suggestions.create!(hackatime_project: "space-farm-2")

  def press(action_id, value, clicker: @user.slack_id)
    action = SlackInteractions::Action.new(slack_user_id: clicker, action_id: action_id, value: value, response_url: nil, channel: "D1", message_ts: "1.2")
    stub_method(Notifications::Slack, :adapter, -> { @adapter }) { Notifications::ButtonHandler.call(action) }
    @adapter.updates.last
  end

  def answer_value(content, label) = JSON.parse(labeled(content, label)[:value])

  test "link_question asks yes or no with two buttons and names no page" do
    content = content_for(queue("link_question", suggestion.id))
    assert_includes content.text, "space-farm-2"
    assert_includes content.text, "Space Farm"
    assert_no_match(/projects page|https?:/, content.text)
    yes = labeled(content, "Yes, link it")
    assert_equal "primary", yes[:style]
    assert_equal "notif:link_question:accept", yes[:action_id]
    assert_equal "notif:link_question:decline", labeled(content, "No")[:action_id]
    assert_equal 2, buttons(content).size
  end

  test "pressing Yes links the Hackatime project through the same service as the projects page and rewrites the message" do
    content = content_for(queue("link_question", suggestion.id))
    update = press("notif:link_question:accept", answer_value(content, "Yes, link it"))
    assert_equal "Linked space-farm-2 to Space Farm.", update[:text]
    assert_equal [ "1.2", "D1" ], [ update[:ts], update[:channel] ]
    assert_nil update[:blocks].find { |block| block[:type] == "actions" }
    assert suggestion.reload.accepted?
    assert @project.hackatime_links.exists?(hackatime_project: "space-farm-2")
  end

  test "pressing No declines and says it will not ask again; pressing again says it was answered" do
    content = content_for(queue("link_question", suggestion.id))
    value = answer_value(content, "No")
    assert_equal "Got it, we won't ask about space-farm-2 again.", press("notif:link_question:decline", value)[:text]
    assert suggestion.reload.declined?
    assert_equal "You already answered that one.", press("notif:link_question:decline", value)[:text]
  end

  test "someone else pressing a link question button changes nothing" do
    content = content_for(queue("link_question", suggestion.id))
    assert_raises(SlackInteractions::WrongClicker) { press("notif:link_question:accept", answer_value(content, "Yes, link it"), clicker: "UOTHER") }
    assert suggestion.reload.pending?
    assert_empty @adapter.updates
  end

  test "a link question whose suggestion is gone gets a friendly line" do
    content = content_for(queue("link_question", suggestion.id))
    value = answer_value(content, "Yes, link it")
    suggestion.destroy!
    assert_equal Notifications::ButtonHandler::NOT_ACTIVE, press("notif:link_question:accept", value)[:text]
  end

  # --- team join request ---

  def team_setup
    @team = Teams::Crew.create!(user: @user)
    @asker = create_user
    @request = Teams::Invites.request_join!(user: @asker, token: @team.invite_token)
    @row = Notification.find_by!(kind: "crew_join_request")
  end

  test "crew_join_request has Accept (primary), Decline and See your team, and its text names who asked" do
    team_setup
    content = content_for(@row)
    assert_includes content.text, "#{@asker.public_name} would like to join your Battletown team."
    assert_no_match(%r{https?://}, content.text)
    assert_equal [ "Accept", "Decline", "See your team" ], buttons(content).map { |b| b[:text][:text] }
    assert_equal "primary", labeled(content, "Accept")[:style]
    assert_equal "#{APP}/dashboard?crew=1", labeled(content, "See your team")[:url]
    assert_equal %w[notif:crew_join_request:accept notif:crew_join_request:decline notif:crew_join_request:open], buttons(content).map { |b| b[:action_id] }
  end

  test "the notif prefix is registered" do
    assert_equal Notifications::ButtonHandler, SlackInteractions.handler_for("notif:crew_join_request:accept")
  end

  test "Accept seats them through Teams::Invites.decide! and rewrites the message in one line with a See your team button" do
    team_setup
    update = press("notif:crew_join_request:accept", answer_value(content_for(@row), "Accept"))
    assert_equal "You accepted #{@asker.public_name} onto your team.", update[:text]
    assert_equal [ "See your team" ], update[:blocks].last[:elements].map { |b| b[:text][:text] }
    assert_equal "accepted", @request.reload.status
    assert TeamMembership.exists?(user_id: @asker.id, team_id: @team.id)
  end

  test "Decline answers no and leaves no buttons" do
    team_setup
    update = press("notif:crew_join_request:decline", answer_value(content_for(@row), "Decline"))
    assert_equal "You declined #{@asker.public_name}.", update[:text]
    assert_nil update[:blocks].find { |block| block[:type] == "actions" }
    assert_equal "declined", @request.reload.status
    assert_not TeamMembership.exists?(user_id: @asker.id)
  end

  test "any member of the team may press, as on the confirm page; someone outside it changes nothing" do
    team_setup
    mate = create_user
    Teams::Crew.seat!(user: mate, team: @team, now: Time.current, config: Teams::Config.current, whose: :them)
    value = answer_value(content_for(@row), "Accept")
    outsider = create_user
    assert_nil press("notif:crew_join_request:accept", value, clicker: outsider.slack_id)
    assert_equal "pending", @request.reload.status
    assert_equal "You accepted #{@asker.public_name} onto your team.", press("notif:crew_join_request:accept", value, clicker: mate.slack_id)[:text]
    assert_equal mate.id, @request.reload.decided_by_id
  end

  test "pressing after the request was answered, or a second time, gets a friendly line and changes nothing" do
    team_setup
    value = answer_value(content_for(@row), "Accept")
    press("notif:crew_join_request:accept", value)
    assert_equal "#{@asker.public_name} is already on your team.", press("notif:crew_join_request:accept", value)[:text]
    assert_equal "#{@asker.public_name} is already on your team.", press("notif:crew_join_request:decline", value)[:text]
    assert_equal "accepted", @request.reload.status
  end

  test "an expired request or an unknown token gets a plain line" do
    team_setup
    value = answer_value(content_for(@row), "Accept")
    @request.update_columns(created_at: 30.days.ago)
    assert_match(/too old/, press("notif:crew_join_request:accept", value)[:text])
    assert_equal Notifications::ButtonHandler::NOT_ACTIVE, press("notif:crew_join_request:accept", { "r" => "nope", "u" => @user.id })[:text]
  end

  test "an unknown action under the notif prefix is told it is not active" do
    assert_equal Notifications::ButtonHandler::NOT_ACTIVE, press("notif:ship_approved:open", {})[:text]
  end

  test "the dispatcher sends text and blocks together for these kinds" do
    travel_to(NOON) { team_setup }
    with_env("NOTIFICATIONS_ENABLED" => "true", "APP_URL" => APP) { Notifications::Dispatcher.run(now: NOON + 1.minute, adapter: @adapter) }
    call = @adapter.calls.find { |c| c[:text].include?(@asker.public_name) }
    assert call
    assert_equal "actions", call[:blocks].last[:type]
  end
end
