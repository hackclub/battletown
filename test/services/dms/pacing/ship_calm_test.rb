require "test_helper"
require_relative "../../../support/pacing_helper"

# The ship ladder stays calm: a return edits the live card instead of sending again, nothing goes while the player is on the site, and a player who ignored their
# last two ship messages gets one a cycle.
class Dms::Pacing::ShipCalmTest < ActiveSupport::TestCase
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

  def long_then_new_session
    code_until(at(4), 225)
    code_until(at(10), 55)
  end

  def ship_sends = DmSend.joins(:dm_message).where(dm_messages: { key: %w[ship_reminder_dm ship_last_call ship_costing] })

  def reasons = DmDecision.where(trigger: "sync").flat_map { |decision| decision.suppressed.map { |entry| entry["reason"] } }

  def old_ship_message!(days_ago, key: "ship_reminder_dm", **attrs)
    message = DmMessage.find_by!(key: key)
    DmSend.create!({ user: @user, dm_message: message, dm_variant: message.variants.first, subject_key: "ship:#{@project.id}:#{900 + days_ago}:s1", status: "sent",
                     sent_at: WED - days_ago.days, vars: { "step" => 1 } }.merge(attrs))
  end

  test "a return while the step's card is still live edits it in place and sends nothing new" do
    long_then_new_session
    first = decide_at(@user, at(10, 5))
    assert first.reload.slack_ts.present?
    adapter.updates.clear
    code_until(at(32), 10)
    decide_at(@user, at(32, 5))
    assert_equal 1, ship_sends.count, "no new ship message"
    edit = adapter.updates.last
    assert edit, "the card was edited with the new numbers"
    assert_not_equal "5h 20m", first.reload.vars["ready_text"], "the card says the clock now"
    assert first.last_edited_at
  end

  test "with no live card left the return sends a new message, counted like any ship message" do
    long_then_new_session
    first = decide_at(@user, at(10, 5))
    first.update_columns(retired_at: at(11))
    code_until(at(32), 10)
    send = decide_at(@user, at(32, 5))
    assert_match(/:r\d+\z/, send.subject_key)
    assert_equal 2, ship_sends.count
  end

  test "no ship step goes while the player is on the site; it goes once they have left" do
    long_then_new_session
    AnalyticsVisit.create!(visit_key: SecureRandom.urlsafe_base64(16), user: @user, started_at: at(10, 0))
    assert_nil decide_at(@user, at(10, 5))
    assert_includes reasons, "on_site"
    assert_not DmDecision.where(swallowed_critical: true).exists?, "on the site is a deferral, not a swallowed message"
    assert_equal "ship_reminder_dm", decide_at(@user, at(10, 30)).dm_message.key
  end

  test "a player who ignored their last two ship messages gets one ship message a cycle, never the heads-up" do
    old_ship_message!(3)
    old_ship_message!(2)
    code_until(at(10), 285) # the heads-up is due
    decide_at(@user, at(10, 30))
    assert_equal 2, ship_sends.count, "step one is held"
    assert_includes reasons, "ship_backoff"
    code_until(at(14), 70) # the last call is due
    last = decide_at(@user, at(14, 30))
    assert_equal 2, last.vars["step"], "the one message of the cycle"
    code_until(at(34), 60) # the next day, the cost step is due
    decide_at(@user, at(34, 30))
    assert_equal 3, ship_sends.count, "one is all this cycle gets"
  end

  test "acting on one ship message ends the back-off" do
    old_ship_message!(3)
    old_ship_message!(2, acted_at: WED - 2.days + 5.minutes)
    code_until(at(10), 285)
    assert_equal 1, decide_at(@user, at(10, 30)).vars["step"]
  end

  test "shipping ends the back-off" do
    old_ship_message!(3)
    old_ship_message!(2)
    insert_ship_sql!(raw_ship_values(@user, @user.active_project, status: "approved", coded_seconds: 5 * 3600, approved_seconds: 5 * 3600, reviewed_at: "2026-12-08 13:00:00",
                                     window_end_date: "2026-12-08", submitted_at: "2026-12-08 12:00:00"))
    Ship.where(user_id: @user.id).update_all(created_at: WED - 1.day)
    assert_not Dms::Pacing::Fatigue.ship_backed_off?(@user, now: at(10))
  end

  test "two ignored ship messages with nothing since is backed off, one is not" do
    old_ship_message!(2)
    assert_not Dms::Pacing::Fatigue.ship_backed_off?(@user, now: at(10))
    old_ship_message!(3)
    assert Dms::Pacing::Fatigue.ship_backed_off?(@user, now: at(10))
  end
end
