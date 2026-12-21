require "test_helper"
require_relative "../../../support/pacing_helper"

# The ship ladder (Dms::Pacing::ShipLadder) through the decider: which step is due at which ship clock, one message per step per cycle, snooze, stop, the cap
# of four, the tired player, and the commit button.
class Dms::Pacing::ShipLadderTest < ActiveSupport::TestCase
  include PacingHelper

  WED = Time.utc(2026, 12, 9) # a Wednesday

  setup do
    seed_pacing
    @user = pacing_player
    connect_hackatime(@user)
  end

  teardown { travel_back }

  def at(hour, minute = 0) = WED + hour.hours + minute.minutes

  # The player coded `minutes` more, ending at `at`, and the sync landed.
  def code_until(at, minutes)
    coded(@user, from: at - minutes.minutes, minutes: minutes)
    @user.hackatime_connection.update_columns(last_synced_at: at)
  end

  def step_of(send) = send&.vars&.fetch("step", nil)

  def sent_count = DmSend.where(status: "sent", host_send_id: nil).count

  def ship_sends = DmSend.joins(:dm_message).where(dm_messages: { key: %w[ship_reminder_dm ship_last_call ship_costing] })

  test "nothing before the ship clock reaches 4.5 hours" do
    code_until(at(10), 269)
    decide_at(@user, at(10, 30))
    assert_empty ship_sends
  end

  test "the daily goal being met, with less than 4.5 hours in the window, sends no ship message" do
    @user.update_columns(pace_minutes: 30) # a goal of 30 minutes, met and then some
    code_until(at(10), 200) # 3h 20m on the ship clock
    state = Dms::Pacing::State.new(@user, now: at(10, 30))
    assert state.goal_met?
    assert_not state.ship_due?
    decide_at(@user, at(10, 30))
    assert_empty ship_sends
  end

  test "the ship clock reaching 4.5 hours sends the ship message, goal or no goal" do
    @user.update_columns(pace_minutes: 300) # a goal of 5 hours, not met by 4.5
    code_until(at(10), 270)
    state = Dms::Pacing::State.new(@user, now: at(10, 30))
    assert_not state.goal_met?
    assert state.ship_due?
    assert_equal 1, step_of(decide_at(@user, at(10, 30)))
  end

  test "the DM's ship decision and the dashboard's agree for the same inputs" do
    [ [ 100, 30 ], [ 269, 30 ], [ 270, 30 ], [ 400, 300 ] ].each_with_index do |(minutes, goal_minutes), i|
      user = pacing_player(email: "agree#{i}@example.test")
      connect_hackatime(user)
      user.update_columns(pace_minutes: goal_minutes)
      coded(user, from: at(10) - minutes.minutes, minutes: minutes)
      state = Dms::Pacing::State.new(user, now: at(10, 30))
      dashboard = Dashboard::NextStep.call(readiness: state.panel.readiness, ship_status: state.panel.ship&.status, window_seconds: state.panel.window_seconds,
                                           uncommitted_seconds: 0, goal_seconds: goal_minutes * 60, today_seconds: state.today_seconds, mode: :v2)
      assert_equal dashboard.step == :ship, state.ship_due?, "#{minutes} minutes coded, goal #{goal_minutes}"
      assert_equal minutes * 60 >= Dashboard::NextStep::LONG_WINDOW, state.ship_due?
    end
  end

  test "step 1 at 4.5 hours, with a Later button" do
    code_until(at(10), 270)
    send = decide_at(@user, at(10, 30))
    assert_equal [ "ship_reminder_dm", 1 ], [ send.dm_message.key, step_of(send) ]
    assert_includes send.vars["_buttons"], "later"
    assert_equal "ship_reminder_dm", send.dm_message.key
    assert_equal "critical", send.dm_message.lane
  end

  test "step 1 is sent once per cycle: the same clock a sync later sends nothing new" do
    code_until(at(10), 270)
    assert decide_at(@user, at(10, 30))
    code_until(at(11, 15), 5)
    assert_nil decide_at(@user, at(11, 30))
    assert_equal 1, ship_sends.count
  end

  test "step 2, the last call, goes when the time left at the full rate is at most a typical session (30 to 60 minutes)" do
    code_until(at(10), 285) # 4.75 hours: the heads-up point plus 15 minutes, 75 minutes before the 6 hour line
    first = decide_at(@user, at(10, 30))
    assert_equal 1, step_of(first), "four and three quarter hours is step 1's turn first (the last call waits for the line to be within the session)"
    code_until(at(14), 70)
    last = decide_at(@user, at(14, 30))
    assert_equal [ "ship_last_call", 2 ], [ last.dm_message.key, step_of(last) ]
  end

  test "when step 1 and step 2 are both due only step 2 goes" do
    code_until(at(10), 320) # 5.33 hours
    send = decide_at(@user, at(10, 30))
    assert_equal 2, step_of(send)
    assert_equal 1, ship_sends.count
  end

  test "step 3 once the clock is past the line, a plain fact with a Stop button and no Later" do
    code_until(at(10), 370)
    send = decide_at(@user, at(10, 30))
    assert_equal [ "ship_costing", 3 ], [ send.dm_message.key, step_of(send) ]
    assert_includes send.vars["_buttons"], "stop_cycle"
    assert_not_includes send.vars["_buttons"], "later"
  end

  test "a step whose own message is switched off is sent in step 1's words" do
    DmMessage.where(key: "ship_costing").update_all(enabled: false)
    code_until(at(10), 370)
    send = decide_at(@user, at(10, 30))
    assert_equal [ "ship_reminder_dm", 3 ], [ send.dm_message.key, step_of(send) ]
  end

  test "a snoozed step waits two hours, returns once, and a second snooze ends it" do
    code_until(at(10), 285)
    first = decide_at(@user, at(10, 30))
    first.update!(acted_at: at(10, 35), action: "later")
    code_until(at(11), 1)
    assert_nil decide_at(@user, at(11, 30)), "inside the two hours"
    back = decide_at(@user, at(12, 40), trigger: :tick)
    assert back, "two hours after the tap it returns once"
    assert_match(/:z\d+\z/, back.subject_key)
    back.update!(acted_at: at(12, 50), action: "later")
    assert_nil decide_at(@user, at(15), trigger: :tick), "snoozed twice: no more of this step"
  end

  test "a snooze that comes back inside quiet hours lapses, nothing is replayed in the morning" do
    code_until(at(19), 285)
    first = decide_at(@user, at(19, 30))
    first.update!(acted_at: at(19, 35), action: "later")
    assert_nil decide_at(@user, at(22, 30), trigger: :tick), "quiet hours"
    assert_nil decide_at(@user, at(31), trigger: :tick), "the next morning, long after the snooze lapsed"
  end

  test "Stop reminding me ends the cycle's messages" do
    code_until(at(10), 370)
    first = decide_at(@user, at(10, 30))
    first.update!(acted_at: at(10, 35), action: "stop_cycle")
    code_until(at(12), 10)
    assert_nil decide_at(@user, at(12, 30))
  end

  test "at most four messages in one cycle, and the cap is not a swallowed critical message" do
    message = DmMessage.find_by!(key: "ship_reminder_dm")
    prefix = "ship:#{@project.id}:0"
    %w[s1 z1 r1 r2].each_with_index do |suffix, n|
      DmSend.create!(user: @user, dm_message: message, dm_variant: message.variants.first, subject_key: "#{prefix}:#{suffix}", status: "sent", sent_at: WED - (n + 1).hours, vars: { "step" => 1 })
    end
    code_until(at(10), 370)
    decide_at(@user, at(10, 30))
    assert_equal 4, ship_sends.count, "nothing new"
    decision = DmDecision.last
    assert_includes decision.suppressed.map { |entry| entry["reason"] }, "cycle_cap"
    assert_not decision.swallowed_critical
  end

  test "a tired player (three ignored critical messages and two late ships) gets only the last call" do
    message = DmMessage.find_by!(key: "ship_reminder_dm")
    3.times { |n| DmSend.create!(user: @user, dm_message: message, dm_variant: message.variants.first, subject_key: "old:#{n}", status: "sent", sent_at: WED - (n + 3).days, vars: {}) }
    2.times { |n| insert_ship_sql!(raw_ship_values(@user, @user.active_project, status: "approved", coded_seconds: 7 * 3600, approved_seconds: 7 * 3600, reviewed_at: "2026-11-#{10 + n} 13:00:00", window_end_date: "2026-11-#{10 + n}", submitted_at: "2026-11-#{10 + n} 12:00:00")) }
    code_until(at(10), 285)
    decide_at(@user, at(10, 30))
    assert_equal 3, ship_sends.count, "step 1 is held for a tired player"
    code_until(at(14), 70)
    last = decide_at(@user, at(14, 30))
    assert_equal 2, step_of(last), "the last call still goes"
  end

  test "a commit button joins the ship message when 30 or more minutes are uncommitted and GitHub is not finding commits" do
    code_until(at(10), 285)
    send = decide_at(@user, at(10, 30))
    assert_includes send.vars["_buttons"], "commit_link"
  end

  test "no commit button when commits are tracked automatically" do
    code_until(at(10), 285)
    landed = Dashboard::NextStep::Result.new(step: :keep_working, window_seconds: 0, uncommitted_seconds: 40 * 60, goal_seconds: 3600, today_seconds: 0, commit_known: true)
    stub_method(Dashboard::NextStep, :for_user, ->(*, **) { landed }) do
      stub_method(Dms::CommitShipReminder, :automatic_commit_tracking?, ->(*) { true }) { @send = decide_at(@user, at(10, 30)) }
    end
    assert_not_includes @send.vars["_buttons"].to_a, "commit_link"
  end

  test "the return trigger: a new session after an away gap sends the best step again" do
    code_until(at(10), 285)
    decide_at(@user, at(10, 30)) # step 1
    DmSend.update_all(retired_at: at(11)) # its card is no longer live (a live card is edited in place instead of a return)
    code_until(at(32), 10) # back the next morning (08:00), after a night away
    send = decide_at(@user, at(32, 5))
    assert send, "the new session sends a step again (the return)"
    assert_match(/:r\d+\z/, send.subject_key)
  end
end
