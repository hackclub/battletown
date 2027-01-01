require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"
require Rails.root.join("db/migrate/20261209170000_seed_project_link_dm")

class Dms::ButtonHandlerTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper

  NOON = Time.utc(2026, 12, 9, 12, 0)

  setup do
    DmMessage.where(key: %w[intro project_link]).destroy_all
    ActiveRecord::Migration.suppress_messages { SeedProjectLinkDm.new.up }
    DmMessage.find_by!(key: "project_link").update!(enabled: true)
    @user = create_user(prize_key: "tshirt")
    HackatimeConnection.create!(user: @user, hackatime_uid: "4242", access_token: "t", scopes: "profile read", connected_at: Time.current)
    travel_to NOON
    { "space-farm" => 7200, "robot" => 3600, "blog" => 1800 }.each do |name, seconds|
      HourEntry.create!(user: @user, source: "hackatime", hackatime_project: name, seconds: seconds, local_date: Date.new(2026, 12, 9),
                        idempotency_key: SecureRandom.hex(8), note: "n")
    end
    @send = pacing_offer(Dms::LinkNudge, @user)
    @adapter = FakeAdapter.new
  end

  teardown { travel_back }

  def press(action_id = "dm:project_link:confirm_1", value: "0", token: @send.token, clicker: @user.slack_id)
    action = SlackInteractions::Action.new(slack_user_id: clicker, action_id: action_id, value: { "t" => token, "v" => value }, response_url: nil,
                                           channel: "D1", message_ts: "1.2")
    stub_method(Notifications::Slack, :adapter, -> { @adapter }) { Dms::ButtonHandler.call(action) }
  end

  def updated = @adapter.updates.last
  def labels = (updated[:blocks].find { |b| b[:type] == "actions" }&.fetch(:elements) || []).map { |e| e[:text][:text] }
  def links = @user.hackatime_links.reload

  test "the handler is registered for the dm prefix" do
    assert_equal Dms::ButtonHandler, SlackInteractions.handler_for("dm:project_link:confirm_1")
  end

  test "confirm with no project makes their Battletown project from exactly that Hackatime project, link method confirmed" do
    press
    link = links.sole

    assert_equal [ "space-farm", "confirmed" ], [ link.hackatime_project, link.link_method ]
    assert_equal 1, @user.projects.count
    assert_equal link.project, @user.projects.sole
    @send.reload
    assert_equal "confirm", @send.action
    assert_not_nil @send.acted_at
    assert_not_nil @send.converted_at
  end

  test "pressing the second candidate links the second one" do
    press("dm:project_link:confirm_2", value: "1")
    assert_equal "robot", links.sole.hackatime_project
  end

  test "confirm with one existing project links it to that project" do
    project = @user.projects.create!(name: "Mine", kind: "undecided")
    press
    assert_equal [ project.id ], links.map(&:project_id)
    assert_equal "confirmed", links.sole.link_method
    assert_equal 1, @user.projects.count
  end

  test "the message is updated in place to a confirmation with only a dashboard link" do
    press

    assert_equal [ "D1", "1.2" ], updated.values_at(:channel, :ts)
    assert_equal "Linked space-farm to Battletown ✓ Your hours count from here.", updated[:text]
    assert_equal updated[:text], updated[:blocks].first[:text][:text]
    assert_equal [ "Open your dashboard" ], labels
    assert_equal Notifications::Links.dashboard, updated[:blocks].last[:elements].sole[:url]
  end

  test "a second tap links nothing more and says the same thing" do
    press
    assert_no_difference [ "HackatimeLink.count", "Project.count" ] do
      press
      press("dm:project_link:confirm_2", value: "1") # even another candidate's button on the same message
    end
    assert_equal [ "space-farm" ], links.map(&:hackatime_project)
    assert_equal 3, @adapter.updates.size
    assert_equal @adapter.updates.first[:text], @adapter.updates.last[:text]
  end

  test "someone else pressing it is refused and nothing changes" do
    stranger = create_user
    assert_raises(SlackInteractions::WrongClicker) { press(clicker: stranger.slack_id) }
    assert_raises(SlackInteractions::WrongClicker) { press(clicker: nil) }

    assert_empty links
    assert_empty @adapter.updates
    assert_nil @send.reload.acted_at
  end

  test "none of these declines every candidate and says so" do
    press("dm:project_link:none", value: nil)

    assert_empty links
    assert_equal "none", @send.reload.action
    assert_nil @send.converted_at
    assert_equal "Got it, we won't ask about those.", updated[:text]
    assert_equal [ "Pick a project on your dashboard" ], labels
    assert_equal %w[space-farm robot blog], @send.vars["candidates"].map { |c| c["name"] }
    assert_empty Dms::LinkNudge.candidates(@user, now: Time.current), "all three are remembered as declined"
  end

  test "none of these also records a decline on the project they already have" do
    project = @user.projects.create!(name: "Mine", kind: "undecided")
    press("dm:project_link:none", value: nil)
    assert_equal %w[blog robot space-farm], project.link_suggestions.where(state: "declined").pluck(:hackatime_project).sort
  end

  test "unsubscribe on the intro DM mutes engine DMs and says how to turn them back on" do
    intro = create_dm(key: "intro", max_sends_per_user: 1, counts_toward_caps: false, variants: [ { label: "default", body: "Hi {goal}" } ])
    send = DmSend.create!(user: @user, dm_message: intro, dm_variant: intro.variants.first, subject_key: "intro:#{@user.id}", status: "sent", sent_at: Time.current)

    press("dm:intro:unsubscribe", value: nil, token: send.token)

    assert @user.reload.dms_muted?
    assert_not_nil send.reload.opted_out_at
    assert_equal "You're unsubscribed, daily reminders included. I'll only message you about your ships, orders and team. Turn Battletown DMs back on any time in Settings.", updated[:text]
    assert_equal Notifications::Links.settings, updated[:blocks].last[:elements].sole[:url]
  end

  test "stale: a project linked another way meanwhile gets a neutral note and nothing is linked" do
    project = @user.projects.create!(name: "Mine", kind: "undecided")
    project.hackatime_links.create!(user: @user, hackatime_project: "other", link_method: "manual")

    assert_no_difference "HackatimeLink.count" do
      press
    end
    assert_equal "You already have a Hackatime project linked, so there's nothing to do here.", updated[:text]
    assert_nil @send.reload.converted_at
  end

  test "stale: a player who muted DMs meanwhile is not linked" do
    @user.mute_dms!
    press
    assert_empty links
    assert_equal Dms::ButtonHandler::NOT_ACTIVE, updated[:text]
  end

  test "stale: an unknown token, a wrong message key and a bad candidate number get the neutral note and no error" do
    press(token: "nope")
    assert_equal Dms::ButtonHandler::NOT_ACTIVE, updated[:text]
    press("dm:intro:unsubscribe", value: nil)
    assert_equal Dms::ButtonHandler::NOT_ACTIVE, updated[:text]
    assert_not @user.reload.dms_muted?
    press("dm:project_link:confirm_3", value: "7")
    assert_equal Dms::ButtonHandler::NOT_ACTIVE, updated[:text]
    press("dm:project_link:confirm_3", value: "../..")
    assert_empty links
  end

  test "answers? is true exactly for the presses that do something, so pasted Block Kit can be checked against it" do
    assert Dms::ButtonHandler.answers?("project_link", "confirm_2")
    assert Dms::ButtonHandler.answers?("project_link", "none")
    assert Dms::ButtonHandler.answers?("intro", "unsubscribe")
    assert Dms::ButtonHandler.answers?("cheer", "later")
    assert Dms::ButtonHandler.answers?(nil, "keep_alerts")
    assert_not Dms::ButtonHandler.answers?("cheer", "confirm_1")
    assert_not Dms::ButtonHandler.answers?("project_link", "button-action")
    assert_not Dms::ButtonHandler.answers?("project_link", nil)

    press("dm:project_link:keep_alerts", value: nil)
    assert_not_equal Dms::ButtonHandler::NOT_ACTIVE, updated[:text]
    press("dm:project_link:button-action", value: "click_me_123")
    assert_equal Dms::ButtonHandler::NOT_ACTIVE, updated[:text]
  end

  test "stale: a project that cannot be linked from here points to the dashboard" do
    2.times { |i| @user.projects.create!(name: "P#{i}", kind: "undecided") }
    press
    assert_empty links
    assert_match(/Pick it on your dashboard/, updated[:text])
    assert_nil @send.reload.converted_at
  end

  test "a tracked link button's press has no token and does nothing" do
    action = SlackInteractions::Action.new(slack_user_id: @user.slack_id, action_id: "dm:project_link:link0", value: nil, response_url: nil, channel: "D1",
                                           message_ts: "1.2")
    stub_method(Notifications::Slack, :adapter, -> { @adapter }) { Dms::ButtonHandler.call(action) }
    assert_empty @adapter.updates
  end

  test "a name the link rules refuse is not linked and points to the dashboard" do
    @send.update!(vars: @send.vars.merge("candidates" => [ { "name" => "a<b>&c", "seconds" => 60 } ]))
    press
    assert_empty links
    assert_empty @user.projects.reload
    assert_match(/Pick it on your dashboard/, updated[:text])
  end

  test "works from the Slack endpoint end to end through the job" do
    action_hash = SlackInteractions::Action.new(slack_user_id: @user.slack_id, action_id: "dm:project_link:confirm_1", value: { "t" => @send.token, "v" => "0" },
                                                response_url: nil, channel: "D1", message_ts: "1.2").to_job_hash
    stub_method(Notifications::Slack, :adapter, -> { @adapter }) { SlackInteractionJob.perform_now(action_hash) }
    assert_equal "space-farm", links.sole.hackatime_project
    assert_equal 1, @adapter.updates.size
  end
end
