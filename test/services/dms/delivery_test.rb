require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"

# An engine DM through the real Dispatcher with a fake adapter: the Block Kit it builds, what is stored from Slack's answer, and how the DmSend follows
# the outbox row. Nothing reaches Slack: the adapter is a FakeAdapter and the network is closed.
class Dms::DeliveryTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper

  NOON = Time.utc(2026, 12, 9, 12, 0)
  APP = "https://battletown.example".freeze

  setup do
    @user = create_user
    @message = create_dm(variants: [ { label: "plain", body: "Nice work, {name}! Open <{link_url}|your project>.",
                                       buttons: [ DmsHelper::LINK_BUTTON, DmsHelper::ACTION_BUTTON ] } ])
    travel_to NOON
  end

  teardown { travel_back }

  def queue(vars: { name: "Sam <@U1> & co", link_url: "https://battletown.example/p" }) = offer(@user, vars: vars, buttons_vars: { project_id: 42 })

  def run_dispatcher(adapter, now: NOON + 1.minute)
    with_env("NOTIFICATIONS_ENABLED" => "true", "APP_URL" => APP) { Notifications::Dispatcher.run(now: now, adapter: adapter) }
  end

  test "the dispatcher sends text and Block Kit: a section, then only the variant's own buttons" do
    send = queue
    adapter = NotificationsHelper::FakeAdapter.new(Notifications::Slack::Result.success(channel: "D0CHAN001", ts: "1700000000.000100"))

    summary = run_dispatcher(adapter)

    assert_equal 1, summary.sent
    call = adapter.calls.sole
    assert_equal @user.slack_id, call[:slack_id]
    assert_equal "Nice work, Sam &lt;@U1&gt; &amp; co! Open <https://battletown.example/p|your project>.", call[:text]
    section, actions = call[:blocks]
    assert_equal({ type: "section", text: { type: "mrkdwn", text: call[:text] } }, section)
    link, action = actions[:elements]
    assert_equal "actions", actions[:type]
    assert_equal [ "button", "Open it", "dm:cheer:link0", "#{APP}/m/#{send.token}?b=0" ], [ link[:type], link[:text][:text], link[:action_id], link[:url] ]
    assert_equal [ "Yes", "dm:cheer:yes", "primary" ], [ action[:text][:text], action[:action_id], action[:style] ]
    assert_equal({ "t" => send.token, "v" => "42" }, JSON.parse(action[:value]))
    assert_equal 2, actions[:elements].size
  end

  test "a variant with no buttons is a section alone, with no stop link and no empty actions block" do
    create_dm(key: "plainmsg", variants: [ { label: "p", body: "Just words" } ])
    offer(@user, "plainmsg", vars: {})
    adapter = NotificationsHelper::FakeAdapter.new
    run_dispatcher(adapter)
    assert_equal [ "section" ], adapter.calls.sole[:blocks].map { |block| block[:type] }
  end

  test "Slack's channel and timestamp are stored on the send, and it is marked sent" do
    send = queue
    run_dispatcher(NotificationsHelper::FakeAdapter.new(Notifications::Slack::Result.success(channel: "D0CHAN001", ts: "1700000000.000100")))

    send.reload
    assert_equal [ "sent", "D0CHAN001", "1700000000.000100", NOON + 1.minute ], [ send.status, send.slack_channel, send.slack_ts, send.sent_at ]
    assert_equal "sent", Notification.find(send.notification_id).status
  end

  test "an adapter that does not really deliver leaves the send skipped as not_delivered, never sent" do
    send = queue
    run_dispatcher(NotificationsHelper::FakeAdapter.new(delivers: false))
    assert_equal [ "skipped", "not_delivered", nil ], send.reload.then { |s| [ s.status, s.skip_reason, s.sent_at ] }
  end

  test "a permanent failure fails the send with the error code" do
    send = queue
    run_dispatcher(NotificationsHelper::FakeAdapter.new(Notifications::Slack::Result.failure("user_not_found", retryable: false)))
    assert_equal [ "failed", "user_not_found" ], send.reload.then { |s| [ s.status, s.skip_reason ] }
  end

  test "a retryable failure leaves the send queued for the next run" do
    send = queue
    run_dispatcher(NotificationsHelper::FakeAdapter.new(Notifications::Slack::Result.failure("ratelimited", retryable: true)))
    assert_equal "queued", send.reload.status
  end

  test "switching the message off before it goes cancels the row and skips the send" do
    send = queue
    @message.update!(enabled: false)
    adapter = NotificationsHelper::FakeAdapter.new

    run_dispatcher(adapter)

    assert_empty adapter.calls
    assert_equal [ "skipped", "subject_gone" ], send.reload.then { |s| [ s.status, s.skip_reason ] }
    assert_equal "cancelled", Notification.find(send.notification_id).status
  end

  test "a person who stops the messages after one is queued gets nothing and the send is skipped" do
    send = queue
    @user.update!(dm_muted_at: Time.current)
    adapter = NotificationsHelper::FakeAdapter.new

    run_dispatcher(adapter)

    assert_empty adapter.calls
    assert_equal [ "skipped", "opted_out" ], send.reload.then { |s| [ s.status, s.skip_reason ] }
  end

  test "quiet hours cancel a queued engine DM instead of holding it, so no backlog is replayed in the morning" do
    queue
    adapter = NotificationsHelper::FakeAdapter.new
    run_dispatcher(adapter, now: Time.utc(2026, 12, 9, 23, 0))
    assert_empty adapter.calls
    assert_equal [ "skipped", "quiet_hours" ], DmSend.sole.then { |send| [ send.status, send.skip_reason ] }
  end

  test "NOTIFICATIONS_ENABLED stays the master switch: nothing is sent without it" do
    queue
    adapter = NotificationsHelper::FakeAdapter.new
    with_env("NOTIFICATIONS_ENABLED" => nil) { Notifications::Dispatcher.run(now: NOON + 1.minute, adapter: adapter) }
    assert_empty adapter.calls
    assert_equal "queued", DmSend.sole.status
  end

  test "a daily reminder goes out as its text and one button to the dashboard, never as an engine DM" do
    due = Time.utc(2026, 11, 11, 18, 30)
    Notifications::Scheduler.schedule_next(@user, now: due - 6.hours)
    adapter = NotificationsHelper::FakeAdapter.new
    run_dispatcher(adapter, now: due + 1.minute)
    assert_equal %w[section actions], adapter.calls.sole[:blocks].map { |block| block[:type] }
    assert_equal "#{APP}/dashboard", adapter.calls.sole[:blocks].last[:elements].sole[:url]
    assert_equal Notifications::Config.current.template("daily_reminder"), adapter.calls.sole[:text]
  end

  test "a button whose value is missing at send time makes the row stale rather than a half-built message" do
    send = queue
    send.update!(vars: { "name" => "Sam", "link_url" => "https://battletown.example/p" })
    adapter = NotificationsHelper::FakeAdapter.new
    run_dispatcher(adapter)
    assert_empty adapter.calls
    assert_equal "skipped", send.reload.status
  end
end
