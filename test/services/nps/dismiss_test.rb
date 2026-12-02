require "test_helper"

# Orpheus sent away: one server write that closes a due prompt, never twice, never when nothing is due.
class Nps::DismissTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 11, 12, 12)

  setup { @user = users(:onboarded) } # first ask due since 2026-11-11 12:00 UTC

  def dismiss(now: NOW, via: "not_now") = Nps::Dismiss.call(user: @user, via: via, now: now)

  def state = NpsState.find_by!(user_id: @user.id)

  test "a due prompt is closed: the clock restarts, the streak is 1, and the unanswered-DM count resets" do
    NpsState.create!(user: @user, dms_unanswered_in_a_row: 2)
    assert dismiss.dismissed?
    assert_equal [ NOW, 1, 0 ], [ state.last_dismissed_at, state.dismissals_in_a_row, state.dms_unanswered_in_a_row ]
    assert_not Nps::Cadence.verdict(@user, state: state, now: NOW + 2.days).due?
    assert Nps::Cadence.verdict(@user, state: state, now: NOW + 3.days).due?
  end

  test "a second tab, a retry or a double click is a no-op and never counts twice" do
    assert dismiss.dismissed?
    again = dismiss(now: NOW + 1.second)
    assert_equal :noop, again.status
    assert_equal 1, state.dismissals_in_a_row
    assert_equal NOW, state.last_dismissed_at
  end

  test "nothing happens while no prompt is due, and no row is left changed" do
    NpsState.create!(user: @user, last_answered_at: NOW - 1.day)
    assert_equal :noop, dismiss.status
    assert_nil state.last_dismissed_at
    assert_equal 0, state.dismissals_in_a_row
  end

  test "a person who is too new is not dismissed into a backoff" do
    @user.update_columns(onboarded_at: NOW - 2.hours)
    assert_equal :noop, dismiss.status
  end

  test "three dismissals in a row, each when due, stretch the wait to 7 days; an answer resets it" do
    at = NOW
    3.times do
      assert dismiss(now: at).dismissed?
      at += 3.days + 1.second
    end
    assert_equal 3, state.dismissals_in_a_row
    last = state.last_dismissed_at
    assert_not Nps::Cadence.verdict(@user, state: state, now: last + 6.days).due?
    assert Nps::Cadence.verdict(@user, state: state, now: last + 7.days).due?

    window = Nps::Cadence.verdict(@user, state: state, now: last + 7.days).window_date
    assert Nps::Submit.call(user: @user, score: 8, source: "orpheus", window_date: window, now: last + 7.days).created?
    assert_equal 0, state.dismissals_in_a_row
    assert_equal 3, Nps::Cadence.verdict(@user, state: state, now: last + 7.days).interval
  end

  test "an unknown way of dismissing is recorded as not_now, and staff and testers are never dismissed" do
    assert dismiss(via: "carrier_pigeon").dismissed?
    assert_tracked(:nps_prompt_dismissed, via: "not_now", streak: "1")
    staff = User.create!(hca_uid: "sim!dismiss", onboarded_at: NOW - 5.days)
    assert_equal :noop, Nps::Dismiss.call(user: staff, now: NOW).status
  end

  test "the shoo path is its own event value, and the event carries no person details" do
    dismiss(via: "shoo")
    event = assert_tracked(:nps_prompt_dismissed, via: "shoo", streak: "1")
    assert_equal({ "via" => "shoo", "streak" => "1" }, event.props)
  end
end
