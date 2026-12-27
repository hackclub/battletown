require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/coins_helper"

# Copy rendering and delivery of the event kinds (link question, ship reminders, ship decisions) through the real
# dispatcher with a fake adapter. No network, nothing real is sent.
class Notifications::EventDeliveryTest < ActiveSupport::TestCase
  include NotificationsHelper
  include ShipsTestSupport
  include CoinsHelper

  D = ->(day) { Date.new(2026, 11, day) }
  NOON = Time.utc(2026, 11, 10, 12)
  CONFIG = Notifications::Config.current
  APP = "https://battletown.example"

  setup do
    @user = create_user
    @project = make_project(@user)
    @reviewer = users(:onboarded)
  end

  def run_dispatcher(adapter, now: NOON + 1.minute, enabled: "true", config: CONFIG)
    with_env("NOTIFICATIONS_ENABLED" => enabled, "APP_URL" => APP) do
      Notifications::Dispatcher.run(now: now, adapter: adapter, config: config)
    end
  end

  def queue(kind, subject_id, key: "#{kind}:#{subject_id}", now: NOON)
    Notifications::Outbox.enqueue(user: @user, kind: kind, subject_id: subject_id, key: key, now: now)
  end

  def approved_ship(coded_hours: 3, message: nil)
    coded_hours.times { |i| code(@user, D[7 + i], HOUR) }
    ship = submit_ship(@project)
    Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, reduction_reason: "Fewer hours", approval_message: message, now: NOON)
    ship.reload
  end

  def text_for(row, user = @user)
    with_env("APP_URL" => APP) { Notifications::Message.build(row, user) }
  end

  # --- copy ---

  test "every event template is short, friendly and names Hack Club correctly" do
    (Notification::EVENT_KINDS - Notification::RETIRED_KINDS - Notification::ENGINE_KINDS).each do |kind|
      template = CONFIG.template(kind)
      assert_operator template.length, :<=, 280, kind
      assert_no_match(/hackclub|HackClub|hack club/, template)
    end
  end

  test "link_question names both projects and asks yes or no" do
    suggestion = @project.link_suggestions.create!(hackatime_project: "space-farm-2")
    text = text_for(queue("link_question", suggestion.id))
    assert_includes text, "space-farm-2"
    assert_includes text, "Space Farm"
    assert_no_match(%r{https?://}, text)
  end

  test "ship_reminder and ship_mvp name the project and the hours" do
    code(@user, D[7], 5 * HOUR)
    code(@user, D[8], 5 * HOUR)
    reminder = text_for(queue("ship_reminder", @project.id, key: "r"))
    mvp = text_for(queue("ship_mvp", @project.id, key: "m"))
    assert_includes reminder, "5 hours on Space Farm"
    assert_includes mvp, "10 hours on Space Farm"
    [ reminder, mvp ].each { |text| assert_no_match(%r{https?://}, text) }
  end

  test "ship_approved gives the hours and the coins; unverified people also get the unlock note" do
    ship = approved_ship
    @user.update_columns(verification_status: "needs_submission")
    text = text_for(queue("ship_approved", ship.id))
    assert_includes text, "approved for 3 hours"
    assert_includes text, "#{ship.coin_breakdown[:total]} coins"
    assert_includes text, "unlock when you verify your identity with Hack Club."
    assert_no_match(%r{https?://}, text)

    @user.update_columns(verification_status: "verified")
    verified = text_for(Notification.find_by!(kind: "ship_approved"))
    assert_no_match(/unlock/, verified)
    assert_no_match(/\{|\}/, verified)
  end

  # A reviewer's message on approval: its own paragraph at the end of the Slack text, whole, and escaped like every value (no mention, no link).
  test "ship_approved with a message to the player ends with the lead-in and the words in quotes; without one the text is unchanged" do
    ship = approved_ship(message: "i love this so much,\ngood work!")
    row = queue("ship_approved", ship.id)
    text = text_for(row)
    assert text.end_with?(%(\n\nA reviewer said: "i love this so much,\ngood work!")), text
    ship.update_columns(approval_message: nil)
    plain = text_for(row)
    assert_no_match(/A reviewer said/, plain)
    assert_equal plain, text.delete_suffix(%(\n\nA reviewer said: "i love this so much,\ngood work!")), "nothing else in the message changes"
    assert_equal "", Notifications::Message.approval_message_text(ship)
  end

  test "ship_approved with changes for next time ends with a For next time list after the message; without any the text is unchanged" do
    ship = approved_ship(message: "so cool!")
    row = queue("ship_approved", ship.id)
    plain = text_for(row)
    ship.update_columns(next_time_todos: [ "Move your playable link to a GitHub release", "Add a README\nwith a screenshot <!channel>" ])
    text = text_for(row)
    assert text.end_with?(%(\n\nA reviewer said: "so cool!"\n\nFor next time:\n- Move your playable link to a GitHub release\n- Add a README with a screenshot &lt;!channel&gt;)), text
    ship.update_columns(next_time_todos: [])
    assert_equal plain, text_for(row)
    assert_equal "", Notifications::Message.next_time_text(ship)
  end

  test "the approval email carries the next-time to-dos for its templates, and nothing when there are none" do
    ship = approved_ship
    row = queue("ship_approved", ship.id)
    assert_nil Notifications::Email::Content.build(row, @user)[:next_time]
    ship.update_columns(next_time_todos: [ "Add a README" ])
    assert_equal [ "Add a README" ], Notifications::Email::Content.build(row, @user)[:next_time]
  end

  test "a message to the player is escaped for Slack: no channel ping, no user mention, no link" do
    ship = approved_ship
    ship.update_columns(approval_message: "<!channel> hi <@U123> <https://evil.example|click> & *bold* https://example.com/x")
    text = text_for(queue("ship_approved", ship.id))
    quoted = text[/A reviewer said: ".*"\z/m]
    assert_equal %(A reviewer said: "&lt;!channel&gt; hi &lt;@U123&gt; &lt;https://evil.example|click&gt; &amp; *bold* https://example.com/x"), quoted
    assert_no_match(/<[!@h]/, text.sub(/\A.*?(?=A reviewer said)/m, ""), "no angle bracket syntax survives in the reviewer's words")
  end

  test "the approval email carries the message whole for its templates, and nothing when there is none" do
    ship = approved_ship
    row = queue("ship_approved", ship.id)
    assert_nil Notifications::Email::Content.build(row, @user)[:approval_message]
    ship.update_columns(approval_message: "Lovely work!\nSee you next time.")
    assert_equal "Lovely work!\nSee you next time.", Notifications::Email::Content.build(row, @user)[:approval_message]
  end

  test "ship_approved says coded versus approved hours with the reason, and the unlock note follows the spend state" do
    5.times { |i| code(@user, D[7 + i], HOUR) }
    ship = submit_ship(@project)
    Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: 4 * HOUR, reduction_reason: "The demo was down for an hour", now: NOON)
    row = queue("ship_approved", ship.id)
    @user.update_columns(verification_status: "needs_submission")
    assert_includes text_for(row), "You coded 5 hours and the reviewer approved 4: The demo was down for an hour."
    email = Notifications::Email::Content.build(row, @user)
    assert_equal "You coded 5 hours and the reviewer approved 4: The demo was down for an hour.", email[:reduction]
    assert_includes email[:unlock_note], "verify your identity with Hack Club"

    @user.update_columns(verification_status: "pending")
    assert_includes Notifications::Email::Content.build(row, @user)[:unlock_note], "finishes checking your identity"
    @user.update_columns(verification_status: "ineligible")
    assert_includes Notifications::Email::Content.build(row, @user)[:unlock_note], "can't be verified for this program"
    @user.update_columns(verification_status: "verified")
    assert_nil Notifications::Email::Content.build(row, @user)[:unlock_note]
    assert_equal "", Notifications::Message.reduction_text(approved_ship_for_full_hours)
  end

  def approved_ship_for_full_hours
    other = make_project(@user, name: "Other", hackatime: "other-proj")
    code(@user, D[20], HOUR, hackatime: "other-proj")
    ship = submit_ship(other)
    Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, reduction_reason: "Fewer hours", now: NOON)
    ship.reload
  end

  test "ship_rejected carries the reason and says the project can't be shipped again" do
    code(@user, D[7], HOUR)
    ship = submit_ship(@project)
    Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: "The demo link does not open")
    text = text_for(Notification.find_by!(kind: "ship_rejected"))
    assert_includes text, "The demo link does not open."
    assert_includes text, "can't be shipped again"
    assert_no_match(%r{https?://}, text)
  end

  test "ship_changes_needed lists the to-dos" do
    code(@user, D[7], HOUR)
    ship = submit_ship(@project)
    Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: [ "Make the demo link open the game", "Add a line to the README on how to play" ])
    assert_empty Notification.where(kind: "ship_rejected")
    text = text_for(Notification.find_by!(kind: "ship_changes_needed"))
    assert_includes text, "\u2022 Make the demo link open the game\n\u2022 Add a line to the README on how to play\n\nDo those"
    assert_not_includes text, APP # the link is a Slack button, never in the text
  end

  test "a to-do with a line break is one line in Slack and in the email" do
    code(@user, D[7], HOUR)
    ship = submit_ship(@project)
    Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: [ "Make the demo link open\nand say which browser", "Add a README" ])
    notification = Notification.find_by!(kind: "ship_changes_needed")
    assert_includes text_for(notification), "\u2022 Make the demo link open and say which browser\n\u2022 Add a README\n"
    assert_equal [ "Make the demo link open and say which browser", "Add a README" ], Notifications::Email::Content.build(notification, @user)[:todos]
  end

  test "Slack lists at most five to-dos, then says how many more are on the ship page" do
    code(@user, D[7], HOUR)
    ship = submit_ship(@project)
    todos = (1..8).map { |n| "Fix thing number #{n}" }
    Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: todos)
    text = text_for(Notification.find_by!(kind: "ship_changes_needed"))
    assert_includes text, "\u2022 Fix thing number 5\n\u2026and 3 more on your ship page.\n\nDo those"
    assert_not_includes text, "Fix thing number 6"
  end

  test "a to-do with a link is never cut through the address, in Slack or in the email, which lists every to-do whole" do
    code(@user, D[7], HOUR)
    ship = submit_ship(@project)
    url = "https://example.com/#{'a' * 160}"
    todos = [ "Read #{'word ' * 20}and open #{url}", "[Open the repo](#{url})", *(3..7).map { |n| "Thing #{n}" } ]
    Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: todos)
    text = text_for(Notification.find_by!(kind: "ship_changes_needed"))
    text.scan(%r{https://example\.com/\S*}) { |found| assert_match(/\Ahttps:\/\/example\.com\/a{160}\)?\z/, found) }
    assert_includes text, "\u2022 Open the repo\n"
    assert_not_includes text, "](" # markdown reduced to its link text
    assert_no_match(/\u2026\./, text)

    content = Notifications::Email::Content.build(Notification.find_by!(kind: "ship_changes_needed"), @user)
    assert_equal todos.size, content[:todos].size
    assert_equal todos, content[:todos], "the email keeps every to-do whole"
  end

  test "a cut reason has no full stop after the ellipsis and keeps a web address whole" do
    cut = Notifications::Message.sentence("word " * 60)
    assert cut.end_with?("\u2026"), cut
    assert_not cut.end_with?("\u2026."), cut
    assert_equal "Plain reason.", Notifications::Message.sentence("Plain reason")
    url = "https://example.com/#{'b' * 200}"
    assert_equal "See\u2026", Notifications::Message.sentence("See #{url}"), "an address that does not fit is dropped, never cut"
    assert_includes Notifications::Message.sentence(url), url, "a line that is only an address keeps it whole"
    assert_includes Notifications::Message.sentence("#{'x' * 130} #{url}"), "#{'x' * 130}\u2026"
    assert_not_includes Notifications::Message.sentence("#{'x' * 130} #{url}"), "https"
  end

  test "names and reasons are shortened and escaped so they cannot open a Slack mention or link" do
    @project.update!(name: "<!channel> & <https://evil.example|click>")
    code(@user, D[7], 5 * HOUR)
    text = text_for(queue("ship_reminder", @project.id))
    assert_includes text, "&lt;!channel&gt; &amp; &lt;https://evil.example|click&gt;"
    assert_no_match(/<!channel>|<https/, text)

    code(@user, D[8], HOUR)
    ship = submit_ship(@project)
    Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: "x" * 300)
    long = text_for(Notification.find_by!(kind: "ship_rejected"))
    assert_operator long.length, :<, 560
  end

  test "a message whose subject is gone or no longer true has no text" do
    suggestion = @project.link_suggestions.create!(hackatime_project: "gone")
    row = queue("link_question", suggestion.id)
    suggestion.update!(state: "declined")
    assert_nil text_for(row)

    reminder = queue("ship_reminder", @project.id, key: "r")
    assert_nil text_for(reminder), "no coded time yet"

    assert_nil text_for(queue("ship_approved", 0, key: "a"))
    other = create_user
    code(@user, D[7], HOUR)
    ship = submit_ship(@project)
    Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: "No.")
    assert_nil text_for(queue("ship_rejected", ship.id, key: "x"), other), "someone else's ship"
  end

  # --- delivery ---

  test "the dispatcher sends an event message once, with the built text, and does not queue a daily reminder for it" do
    suggestion = @project.link_suggestions.create!(hackatime_project: "space-farm-2")
    row = queue("link_question", suggestion.id)
    adapter = NotificationsHelper::FakeAdapter.new
    summary = run_dispatcher(adapter)
    run_dispatcher(adapter)

    assert_equal 1, summary.sent
    call = adapter.calls.sole
    assert_equal @user.slack_id, call[:slack_id]
    assert_includes call[:text], "space-farm-2"
    assert row.reload.sent?
    assert_equal 0, Notification.pending.where(user_id: @user.id).count
  end

  test "the kill switch off sends nothing and leaves the row waiting" do
    row = queue("ship_approved", approved_ship.id)
    [ nil, "false", "" ].each do |value|
      adapter = NotificationsHelper::FakeAdapter.new
      run_dispatcher(adapter, enabled: value)
      assert_empty adapter.calls
    end
    assert row.reload.pending?
  end

  test "someone who opts out after the row was queued gets nothing" do
    row = queue("ship_approved", approved_ship.id)
    Notifications::Preferences.update!(@user, "ship_approved" => "0")
    adapter = NotificationsHelper::FakeAdapter.new
    summary = run_dispatcher(adapter)

    assert_empty adapter.calls
    assert_equal 1, summary.cancelled
    assert_equal [ "cancelled", "opted_out" ], [ row.reload.status, row.last_error_code ]
  end

  test "opting out of the daily reminder after it was queued stops it and queues no new one" do
    daily = Notifications::Scheduler.schedule_next(@user, now: NOON)
    Notifications::Preferences.update!(@user, "daily_reminder" => "0")
    adapter = NotificationsHelper::FakeAdapter.new
    run_dispatcher(adapter, now: daily.due_at + 1.minute)

    assert_empty adapter.calls
    assert daily.reload.cancelled?
    assert_equal 0, Notification.pending.where(user_id: @user.id).count
  end

  test "a person who lost their Slack id after queueing gets nothing" do
    row = queue("ship_approved", approved_ship.id)
    @user.update_columns(slack_id: nil)
    adapter = NotificationsHelper::FakeAdapter.new
    run_dispatcher(adapter)
    assert_empty adapter.calls
    assert row.reload.cancelled?
  end

  test "quiet hours move an event message to the end of the person's quiet window" do
    row = queue("ship_approved", approved_ship.id, now: Time.utc(2026, 11, 10, 22, 30))
    adapter = NotificationsHelper::FakeAdapter.new
    summary = run_dispatcher(adapter, now: Time.utc(2026, 11, 10, 23, 0))
    assert_empty adapter.calls
    assert_equal 1, summary.deferred
    assert_equal Time.utc(2026, 11, 11, 7, 0), row.reload.due_at

    run_dispatcher(adapter, now: Time.utc(2026, 11, 11, 7, 1))
    assert_equal 1, adapter.calls.size
    assert row.reload.sent?
  end

  test "an event message older than the lateness limit is dropped, not sent" do
    row = queue("ship_approved", approved_ship.id, now: NOON - 3.days)
    adapter = NotificationsHelper::FakeAdapter.new
    run_dispatcher(adapter)
    assert_empty adapter.calls
    assert_equal [ "cancelled", "stale" ], [ row.reload.status, row.last_error_code ]
  end

  test "a reminder whose hours no longer count toward the project is dropped" do
    code(@user, D[7], 5 * HOUR)
    row = queue("ship_reminder", @project.id)
    @project.hackatime_links.destroy_all
    adapter = NotificationsHelper::FakeAdapter.new
    run_dispatcher(adapter)
    assert_empty adapter.calls
    assert_equal "subject_gone", row.reload.last_error_code
  end

  test "a failed event message is retried by the normal backoff and logs no personal data" do
    row = queue("ship_approved", approved_ship.id)
    adapter = NotificationsHelper::FakeAdapter.new(Notifications::Slack::Result.failure("ratelimited", retryable: true))
    logs = capture_logs { run_dispatcher(adapter) }
    assert row.reload.pending?
    assert_equal 1, row.attempts
    assert_no_match(/#{@user.slack_id}|coins|approved for|#{APP}/, logs)
  end

  test "event messages and their logs never contain the Slack id or the email" do
    suggestion = @project.link_suggestions.create!(hackatime_project: "space-farm-2")
    queue("link_question", suggestion.id)
    logs = capture_logs { run_dispatcher(NotificationsHelper::FakeAdapter.new) }
    assert_no_match(/#{@user.slack_id}/, logs)
    assert_equal 0, Notification.where(user_id: @user.id).where("idempotency_key ~ ?", "@").count
  end
end
