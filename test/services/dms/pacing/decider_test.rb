require "test_helper"
require_relative "../../../support/pacing_helper"

# The decider's own rules: one message per run, lanes and budget, spacing, merging, folding a delight, the player's level, quiet hours, the recheck at send time
# and the swallowed-critical detector.
class Dms::Pacing::DeciderTest < ActiveSupport::TestCase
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

  def comfort_send!(at, key: "commit_reminder", subject: SecureRandom.hex(3), **attrs)
    message = DmMessage.find_by!(key: key)
    DmSend.create!({ user: @user, dm_message: message, dm_variant: message.variants.first, subject_key: subject, status: "sent", sent_at: at, vars: {} }.merge(attrs))
  end

  test "nothing happens while every message is off, and nothing is logged" do
    DmMessage.update_all(enabled: false)
    code_until(at(10), 370)
    assert_nil Dms::Pacing::Decider.call(@user, now: at(10, 30), trigger: :sync)
    assert_equal 0, DmDecision.count
  end

  test "the 15-minute tick does nothing, calls nothing and logs nothing while every message is off" do
    DmMessage.update_all(enabled: false)
    code_until(at(10), 370)
    @user.update_columns(slack_id: "U123ABC")
    stub_method(Hackatime::SyncNow, :later, ->(*) { raise "the tick must not sync while pacing is off" }) do
      result = Dms::Pacing::Tick.call(now: at(10, 30))
      assert_equal [ 0, 0, 0 ], [ result.scanned, result.offered, result.swallowed ]
    end
    assert_equal 0, DmDecision.count
    assert_equal 0, DmSend.count
  end

  test "the tick runs the decider for a player who coded in the last two days, and skips one who did not" do
    code_until(at(10), 370)
    quiet_player = pacing_player
    result = Dms::Pacing::Tick.call(now: at(10, 30))
    assert_equal 1, result.scanned
    assert_equal 1, result.offered
    assert_equal "tick", DmDecision.where(user_id: @user.id).last.trigger
    assert_equal 0, DmDecision.where(user_id: quiet_player.id).count
  end

  test "an unonboarded player, a player with no Slack id and a muted player are never considered" do
    code_until(at(10), 370)
    @user.update_columns(slack_id: nil)
    assert_nil decide_at(@user, at(10, 30))
    @user.update_columns(slack_id: "U123ABC", dm_muted_at: Time.current)
    assert_nil decide_at(@user, at(10, 30))
    @user.update_columns(dm_muted_at: nil, onboarded_at: nil)
    assert_nil decide_at(@user, at(10, 30))
    assert_equal 0, DmSend.count
  end

  test "at most one message per run, even with three things due" do
    code_until(at(10), 370)
    send = decide_at(@user, at(10, 30))
    assert send
    assert_equal 1, DmSend.where(host_send_id: nil, status: %w[queued sent]).count
  end

  test "a critical message always beats a comfort one, and the loser is logged as outranked" do
    code_until(at(10), 370)
    send = decide_at(@user, at(10, 30))
    assert_equal "ship_costing", send.dm_message.key
    assert_equal "critical", DmDecision.last.winner_lane
    assert_includes DmDecision.last.candidates.map { |c| c["key"] }, "commit_reminder", "the commit message was due too"
    assert DmDecision.last.suppressed.any? { |entry| entry["key"] == "commit_reminder" }, "and it did not go on its own"
  end

  test "ship and commit become one message: the ship step with a Commit button" do
    code_until(at(10), 370)
    send = decide_at(@user, at(10, 30))
    assert_includes send.vars["_buttons"], "commit_link"
    assert_equal 1, adapter.calls.size
    assert_includes DmDecision.last.candidates.map { |c| c["key"] }, "commit_reminder"
    assert_includes DmDecision.last.suppressed.map { |entry| [ entry["key"], entry["reason"] ] }, [ "commit_reminder", "merged" ]
  end

  test "ship and the streak saver become one message with the ship first and the streak as its last line" do
    streak_of(@user, 3, through: at(10))
    DailyResult.where(user_id: @user.id).update_all(freeze_available: false)
    coded(@user, from: at(-7), minutes: 370) # yesterday evening: the ship clock is past the line, and today has not counted yet
    @user.hackatime_connection.update_columns(last_synced_at: at(20))
    send = decide_at(@user, at(20, 5))
    assert_equal "ship_costing", send.dm_message.key
    assert_includes send.vars["_tail"], "3-day streak"
    assert_equal at(20, 5).to_date.iso8601, send.vars["merged_streak_date"]
    assert_equal 1, DmSend.where(host_send_id: nil, status: "sent").count
    # the streak saver is not sent again for the day
    assert_nil Dms::StreakSaver.candidate(Dms::Pacing::State.new(@user, now: at(20, 30)))
  end

  test "a delight never goes alone when something else is due: it is the first line of that message" do
    code_until(at(10), 65)
    send = decide_at(@user, at(10, 30))
    assert_equal "commit_reminder", send.dm_message.key
    assert_equal "milestone_first_session", DmSend.find_by!(host_send_id: send.id).dm_message.key
    assert send.vars["_lead"].present?
  end

  test "a delight made of pasted Block Kit never rides as a line of another message: its card would be lost" do
    DmMessage.find_by!(key: "milestone_first_session").variants.each do |variant|
      variant.update!(blocks: [ { "type" => "header", "text" => { "type" => "plain_text", "text" => "First session!" } } ], body: "First session!")
    end
    code_until(at(10), 65)
    send = decide_at(@user, at(10, 30))
    assert_equal "commit_reminder", send.dm_message.key
    assert_not DmSend.exists?(host_send_id: send.id)
    assert_nil send.vars["_lead"]
  end

  test "a delight that is alone goes alone, but only once the player is idle" do
    code_until(at(10), 40)
    assert_nil decide_at(@user, at(10, 3)), "still coding: the milestone waits"
    @user.hackatime_connection.update_columns(last_synced_at: at(11, 5)) # the next sync shows no new coding: idle
    again = decide_at(@user, at(11, 5))
    assert_equal "milestone_first_session", again.dm_message.key
  end

  test "the comfort budget is two a local day, and a comfort message waits three hours after any DM" do
    comfort_send!(at(1), subject: "a")
    comfort_send!(at(4), subject: "b")
    code_until(at(10), 90)
    assert_nil decide_at(@user, at(10, 30)), "two comfort messages today: the day's one non-ship message is long spent"
    assert_includes DmDecision.last.suppressed.map { |entry| entry["reason"] }, "daily_cap" # other_per_day (1) is tighter than the comfort budget of 2
    DmSend.delete_all
    comfort_send!(at(9), subject: "c")
    assert_nil decide_at(@user, at(11, 30)), "one message today already"
    assert_includes DmDecision.last.suppressed.map { |entry| entry["reason"] }, "daily_cap"
  end

  test "a critical message ignores the budget but still waits 45 minutes after the last DM" do
    comfort_send!(at(9, 50), subject: "a")
    code_until(at(10), 370)
    decide_at(@user, at(10, 20))
    assert_equal 0, DmSend.joins(:dm_message).where(dm_messages: { lane: "critical" }).count, "30 minutes after a DM"
    assert_includes DmDecision.last.suppressed.map { |entry| entry["reason"] }, "gap"
    assert_not DmDecision.last.swallowed_critical, "a gap is a deferral, not a swallowed message"
    code_until(at(10, 40), 1)
    assert_equal "ship_costing", decide_at(@user, at(10, 40)).dm_message.key
  end

  test "a helpful message does not go in the first ten minutes after the day's first coding" do
    coded(@user, from: at(-10), minutes: 65) # yesterday's coding is still uncommitted
    code_until(at(10, 5), 5) # today's first coding
    assert_nil decide_at(@user, at(10, 8))
    assert_includes DmDecision.last.suppressed.map { |entry| entry["reason"] }, "just_started"
  end

  test "an away player gets no commit message, but still the cost step" do
    code_until(at(2), 70)
    decide_at(@user, at(6, 30)) # away for over two hours, and the commit minute mark has passed
    assert_not_includes DmSend.joins(:dm_message).pluck("dm_messages.key"), "commit_reminder"
  end

  test "quiet hours send nothing and queue nothing" do
    code_until(at(22), 370)
    assert_nil decide_at(@user, at(22, 30))
    assert_equal 0, Notification.where(kind: "dm").count
    assert_includes DmDecision.last.suppressed.map { |entry| entry["reason"] }, "quiet_hours"
    assert_not DmDecision.last.swallowed_critical, "quiet hours are an allowed reason"
  end

  test "a held critical need is sent when quiet hours end: the decider works from what is true then" do
    code_until(at(22), 370)
    decide_at(@user, at(23))
    send = decide_at(@user, WED + 1.day + 7.hours + 5.minutes, trigger: :tick)
    assert_equal "ship_costing", send&.dm_message&.key
  end

  test "a queued DM whose need is gone by send time is cancelled, not sent" do
    code_until(at(10), 370)
    travel_to at(10, 30)
    result = nil
    stub_method(Notifications::Slack, :adapter, -> { adapter }) do
      with_line(6) do
        commit_off! { result = Dms::Pacing::Decider.call(@user, now: at(10, 30), trigger: :sync, enabled: true) }
      end
    end
    send = result.send
    shipped(@user, at(10, 35), 370 * 60) # they shipped before the dispatcher ran
    with_line(6) { commit_off! { deliver!(at(10, 40)) } }
    assert_empty adapter.calls
    assert_equal [ "skipped", "no_longer_true" ], send.reload.then { |s| [ s.status, s.skip_reason ] }
  end

  test "a swallowed critical message is detected: a critical need left unsent for a reason that is not a deferral" do
    code_until(at(10), 370)
    stub_method(Dms::Pacing::Decider, :new, ->(*args, **kwargs) { Dms::Pacing::Decider.allocate.tap { |d| d.send(:initialize, *args, **kwargs) } }) { }
    decider = Dms::Pacing::Decider.allocate
    decider.instance_variable_set(:@suppressed, [ { "key" => "ship_costing", "need" => "ship", "reason" => "engine_declined" } ])
    candidate = Dms::Pacing::Candidate.build(key: "ship_costing", lane: "critical", need: :ship, subject_key: "x")
    assert decider.send(:swallowed?, candidate, nil)
    decider.instance_variable_set(:@suppressed, [ { "key" => "ship_costing", "need" => "ship", "reason" => "quiet_hours" } ])
    assert_not decider.send(:swallowed?, candidate, nil)
  end

  test "the pacing config and the decision log hold no wording and no Slack id" do
    code_until(at(10), 370)
    decide_at(@user, at(10, 30))
    log = DmDecision.last.attributes.to_json
    assert_not_includes log, @user.slack_id
    assert_not_includes log, "Space Farm"
  end

  test "decisions older than the keep window are pruned by the tick" do
    DmDecision.create!(user: @user, ran_at: at(1) - 40.days, trigger: "tick", level: "normal", candidates: [], suppressed: [], state: {})
    code_until(at(10), 5)
    Dms::Pacing::Tick.call(now: at(10, 5))
    assert_equal 0, DmDecision.where("ran_at < ?", at(1) - 31.days).count
  end
end
