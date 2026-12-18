require "test_helper"
require_relative "../../../support/pacing_helper"

# The over-messaging fixes (2026-12-18): a return never repeats the message of the session that triggered it, a queued message counts like a sent one, at most
# three Slack messages a local day across the engine and the old reminders, the ship ladder's own day limits, the old daily reminder standing aside for an engine
# DM, and the intro reaching a player nothing else is due for.
class Dms::Pacing::DailyLimitsTest < ActiveSupport::TestCase
  include PacingHelper

  WED = Time.utc(2026, 12, 9)

  setup do
    seed_pacing
    @user = pacing_player
    connect_hackatime(@user)
  end

  teardown { travel_back }

  def at(hour, minute = 0) = WED + hour.hours + minute.minutes

  def code_until(at, minutes)
    coded(@user, from: at - minutes.minutes, minutes: minutes)
    @user.hackatime_connection.update_columns(last_synced_at: at)
  end

  # A long session, a break, then a short new session: a ship due (5h on the clock at 6h line) with a "new session after an away gap" at 10:00.
  def long_then_new_session
    code_until(at(4), 225)
    code_until(at(10), 55)
  end

  def engine_send!(at, key: "commit_reminder", subject: SecureRandom.hex(3), status: "sent", **attrs)
    message = DmMessage.find_by!(key: key)
    DmSend.create!({ user: @user, dm_message: message, dm_variant: message.variants.first, subject_key: subject, status: status, sent_at: at, vars: {} }.merge(attrs))
  end

  def old_notification!(kind, sent_at, user: @user)
    Notification.create!(user: user, kind: kind, channel: "slack_dm", status: "sent", scheduled_for: sent_at, due_at: sent_at, sent_at: sent_at, subject_id: 1,
                         idempotency_key: "#{kind}:#{user.id}:#{SecureRandom.hex(4)}")
  end

  # The decider ran and no SHIP message went (a comfort message such as the commit reminder may: the ship limits are about the ship ladder).
  def assert_no_new_ship(now, ship_count)
    decide_at(@user, now)
    assert_equal ship_count, ship_sends.count
  end

  def reasons = DmDecision.last.suppressed.map { |entry| entry["reason"] }

  def ship_sends = DmSend.joins(:dm_message).where(dm_messages: { key: %w[ship_reminder_dm ship_last_call ship_costing] })

  test "a second run in the same session does not send the heads-up again (the return belongs to a LATER session)" do
    long_then_new_session
    first = decide_at(@user, at(10, 5))
    assert_equal "ship_reminder_dm", first.dm_message.key
    assert first.reload.slack_ts.present?, "delivered: its card is live, which used to open the 45-minute gap"
    code_until(at(10, 6), 1)
    assert_nil decide_at(@user, at(10, 6)), "the session that triggered the message is not a return"
    assert_equal 1, ship_sends.count
  end

  test "a message still waiting in the queue counts for the gap and the ship ladder, so a second run a minute later sends nothing" do
    long_then_new_session
    first = decide_at(@user, at(10, 5), deliver: false)
    assert_equal "queued", first.status
    second = decide_at(@user, at(10, 6), deliver: false)
    assert_nil second
    assert_equal 1, ship_sends.count
    assert_equal at(10, 5), Dms::Pacing::State.new(@user, now: at(10, 6)).last_send_at, "the queued message is the last send for the gap"
  end

  test "the return trigger may fire once per cycle" do
    long_then_new_session
    decide_at(@user, at(10, 5)) # step 1
    DmSend.update_all(retired_at: at(11)) # no live card: the return sends
    code_until(at(32), 10)
    assert_match(/:r\d+\z/, decide_at(@user, at(32, 5)).subject_key) # the first return, the next morning
    code_until(at(36), 5)
    code_until(at(56), 10) # another away gap, a third session
    assert_no_new_ship(at(56, 5), 2) # the heads-up and its one return
  end

  test "one non-ship message a local day across the engine and the old reminders: the commit reminder waits once the daily reminder went" do
    old_notification!("daily_reminder", at(2))
    code_until(at(10), 90)
    assert_equal 1, Dms::Pacing::DailyCap.count(@user, now: at(10, 30))
    assert_nil decide_at(@user, at(10, 30))
    assert_includes reasons, "daily_cap"
    assert_not DmDecision.last.swallowed_critical
  end

  test "the engine's own non-ship message also uses the day's one, and the intro and ship steps are outside it" do
    engine_send!(at(2), subject: "a")
    engine_send!(at(3), key: "ship_reminder_dm", subject: "ship:#{@project.id}:999:s1", vars: { "step" => 1 })
    assert_equal 1, Dms::Pacing::DailyCap.count(@user, now: at(10))
    code_until(at(10), 90)
    assert_nil decide_at(@user, at(10, 30))
    assert_includes reasons, "daily_cap"
  end

  test "a ship message still goes after the day's other message was used (never held by the daily cap)" do
    engine_send!(at(2), subject: "a")
    old_notification!("daily_reminder", at(8))
    code_until(at(10), 370)
    assert_equal 2, Dms::Pacing::DailyCap.count(@user, now: at(10, 30))
    assert_equal "ship_costing", decide_at(@user, at(10, 30)).dm_message.key
    assert_not_includes reasons, "daily_cap"
  end

  test "results the player caused never count toward the cap" do
    %w[ship_approved ship_rejected ship_changes_needed order_fulfilled crew_join_request].each { |kind| old_notification!(kind, at(8)) }
    engine_send!(at(2), subject: "a")
    code_until(at(10), 370)
    assert_equal 1, Dms::Pacing::DailyCap.count(@user, now: at(10, 30)) # only the commit reminder
    assert_equal "ship_costing", decide_at(@user, at(10, 30)).dm_message.key
  end

  test "the cap runs on the player's own local day" do
    @user.update_columns(time_zone: "Pacific Time (US & Canada)") # UTC-8: the local day of 2026-12-09 runs 08:00 to 08:00 UTC
    3.times { |n| engine_send!(at(7, n), subject: "late#{n}") } # still December 8 locally
    assert_equal 0, Dms::Pacing::DailyCap.count(@user, now: at(12))
    assert_equal 3, Dms::Pacing::DailyCap.count(@user, now: at(7, 30))
  end

  test "the heads-up and the last call may share a day, nothing else: one ship message a local day" do
    code_until(at(10), 280) # step 1
    assert_equal "ship_reminder_dm", decide_at(@user, at(10, 30)).dm_message.key
    code_until(at(14), 40) # clock 320: the last call is due (line 6h, typical session 45m)
    assert_equal "ship_last_call", decide_at(@user, at(14, 30)).dm_message.key, "the last call may follow the day's heads-up"
    code_until(at(18), 45) # clock past 6h: the cost step is due, but two ship messages went today
    assert_no_new_ship(at(19), 2)
    assert_includes DmDecision.where(trigger: "sync").flat_map { |d| d.suppressed.map { |e| e["reason"] } }, "ship_day_cap"
  end

  test "a second heads-up the same day is held: the heads-up is one message a day" do
    engine_send!(at(6), key: "ship_reminder_dm", subject: "ship:#{@project.id}:0:s1", vars: { "step" => 1 })
    code_until(at(10), 280)
    state = Dms::Pacing::State.new(@user, now: at(10, 30))
    candidate = Dms::Pacing::ShipLadder.candidate(state)
    assert_nil candidate, "step 1 was offered this cycle already and this is not a return"
    engine_send!(at(7), key: "ship_last_call", subject: "ship:#{@project.id}:0:s2", vars: { "step" => 2 })
    assert Dms::Pacing::ShipLadder.block_reason(state, Struct.new(:step, :subject_key).new(2, "x")) == :ship_day_cap
  end

  test "the cost step never repeats on one day, and may go the next day" do
    engine_send!(at(9), key: "ship_costing", subject: "ship:#{@project.id}:999:s3", vars: { "step" => 3 }) # an earlier cycle's cost message, the same day
    code_until(at(14), 370)
    assert_no_new_ship(at(14, 30), 1)
    assert_includes reasons, "ship_day_cap"
    code_until(at(32), 5)
    assert_equal "ship_costing", decide_at(@user, at(32, 5)).dm_message.key, "a new local day, a new cost message (a new subject too: this is a return)"
  end

  test "the old daily reminder stands aside on a day the engine already messaged the player" do
    create_user_row = ->(email) { pacing_player(email: email) }
    user = create_user_row.call("dr@example.test")
    row = Notification.create!(user: user, kind: "daily_reminder", channel: "slack_dm", status: "pending", scheduled_for: at(13), due_at: at(13), idempotency_key: "dr:#{user.id}:x")
    message = DmMessage.find_by!(key: "commit_reminder")
    DmSend.create!(user: user, dm_message: message, dm_variant: message.variants.first, subject_key: "c", status: "sent", sent_at: at(9), vars: {})
    user.update_columns(coding_days: 127, coding_time: "13:00")
    adapter = NotificationsHelper::FakeAdapter.new
    with_env("NOTIFICATIONS_ENABLED" => "true") { Notifications::Dispatcher.run(now: at(13, 1), adapter: adapter) }
    assert_empty adapter.calls
    assert_equal "cancelled", row.reload.status
    assert_equal "engine_dm_today", row.last_error_code
  end

  test "the old daily reminder still goes on a day with no engine message, and a held-out offer is not a message" do
    user = pacing_player(email: "dr2@example.test")
    user.update_columns(coding_days: 127, coding_time: "13:00")
    message = DmMessage.find_by!(key: "commit_reminder")
    DmSend.create!(user: user, dm_message: message, subject_key: "held", status: "held_out", holdout: true, vars: {}) # the comparison group
    row = Notification.create!(user: user, kind: "daily_reminder", channel: "slack_dm", status: "pending", scheduled_for: at(13), due_at: at(13), idempotency_key: "dr:#{user.id}:y")
    adapter = NotificationsHelper::FakeAdapter.new
    with_env("NOTIFICATIONS_ENABLED" => "true") { Notifications::Dispatcher.run(now: at(13, 1), adapter: adapter) }
    assert_equal 1, adapter.calls.size
    assert_equal "sent", row.reload.status
  end

  test "an old nudge is held once the day's cap is reached, a result the player caused is not" do
    user = pacing_player(email: "dr3@example.test")
    3.times { |n| old_notification!("ship_mvp", at(5 + n), user: user) }
    capped = Notification.create!(user: user, kind: "link_question", channel: "slack_dm", status: "pending", subject_id: 1, scheduled_for: at(13), due_at: at(13), idempotency_key: "lq:#{user.id}")
    adapter = NotificationsHelper::FakeAdapter.new
    with_env("NOTIFICATIONS_ENABLED" => "true") { Notifications::Dispatcher.run(now: at(13, 1), adapter: adapter) }
    assert_equal "cancelled", capped.reload.status
    assert_equal "daily_cap", capped.last_error_code
  end

  test "a player with nothing due who never had the intro is offered it, once quiet hours and the cap allow" do
    DmMessage.where(key: "intro").destroy_all
    create_dm(key: "intro", max_sends_per_user: 1, counts_toward_caps: false, variants: [ { label: "default", body: "Hi {goal}" } ])
    assert Dms::Intro.pending?(@user)
    code_until(at(10), 20) # nothing is due: no ship, no streak, nothing helpful yet
    send = decide_at(@user, at(10, 2), trigger: :tick)
    assert_equal "intro", send&.dm_message&.key
    assert_not Dms::Intro.pending?(@user.reload)
    assert_nil decide_at(@user, at(10, 17), trigger: :tick), "once"
    quiet = pacing_player(email: "q@example.test")
    connect_hackatime(quiet)
    assert_nil decide_at(quiet, at(23), trigger: :tick), "not in quiet hours"
  end

  # Player 139, 2026-12-18: the decider looked at 21:01:06 (nothing sent yet), the old reminder went at 21:01:08, and the decider's streak saver was queued at 21:05 and
  # sent at 21:06, after the cap had been taken. The queued DM is checked again when it is about to go.
  def queued_engine_dm!(key, user: @user, due: at(13), subject: SecureRandom.hex(3), vars: {})
    message = DmMessage.find_by!(key: key)
    send = DmSend.create!(user: user, dm_message: message, dm_variant: message.variants.first, subject_key: subject, status: "queued", vars: vars)
    row = Notifications::Outbox.enqueue(user: user, kind: "dm", subject_id: send.id, key: "dm:#{send.id}", now: due)
    send.update!(notification_id: row.id)
    [ send, row ]
  end

  # The message's own "still true?" check is not what these tests are about.
  def still_true(&block) = stub_method(Dms::Pacing::Recheck, :verdict, ->(*) { Dms::Pacing::Recheck::Verdict.new(true, nil) }, &block)

  def run_dispatcher(now)
    adapter = NotificationsHelper::FakeAdapter.new
    with_env("NOTIFICATIONS_ENABLED" => "true") { Notifications::Dispatcher.run(now: now, adapter: adapter) }
    adapter
  end

  test "a queued engine DM is cancelled at send time when the old reminder went after the decider chose it (the player 139 sequence)" do
    @user.update_columns(coding_days: 127, coding_time: "13:00")
    old_notification!("daily_reminder", at(13, 1)) # sent after the decider ran, before the DM was queued
    send, row = queued_engine_dm!("commit_reminder", due: at(13, 5))
    adapter = run_dispatcher(at(13, 6))
    assert_empty adapter.calls
    assert_equal "cancelled", row.reload.status
    assert_equal "daily_cap", row.last_error_code
    assert_equal "skipped", send.reload.status
  end

  test "a queued engine DM is not held when nothing else was sent today, and a ship step is never held by the cap" do
    send, row = queued_engine_dm!("commit_reminder", due: at(13, 5))
    still_true { run_dispatcher(at(13, 6)) }
    assert_not_equal "daily_cap", row.reload.last_error_code
    old_notification!("daily_reminder", at(14))
    ship, ship_row = queued_engine_dm!("ship_reminder_dm", due: at(14, 5), subject: "ship:x:0:s1", vars: { "step" => 1 })
    still_true do
      assert_not Dms::Pacing::DailyCap.breaks_at_send?(ship, now: at(14, 6))
    end
  end

  test "two queued engine DMs do not cancel each other: only what was sent counts at send time" do
    _a, row_a = queued_engine_dm!("commit_reminder", due: at(13, 5), subject: "a")
    _b, row_b = queued_engine_dm!("streak_saver", due: at(13, 5), subject: "b", vars: { "date" => at(13).to_date.iso8601 })
    still_true { run_dispatcher(at(13, 6)) }
    row_a.reload
    row_b.reload
    assert_not_includes [ row_a.last_error_code, row_b.last_error_code ], "daily_cap"
  end
end
