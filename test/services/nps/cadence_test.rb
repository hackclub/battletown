require "test_helper"

# Nps::Cadence.verdict is pure, so every case builds its own unsaved user and state and passes `now` in. Instants are relative to NOW,
# never hardcoded dates, except where a daylight saving change is the point (case 23).
class Nps::CadenceTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 11, 12, 12)
  CONFIG = Nps::Config.current

  def person(onboarded_ago: 10.days, zone: "UTC", uid: "ident!cadence")
    User.new(hca_uid: uid, onboarded_at: NOW - onboarded_ago, time_zone: zone)
  end

  def state(**attrs) = NpsState.new(**attrs)

  def verdict(user = person, st = nil, now: NOW) = Nps::Cadence.verdict(user, state: st, now: now, config: CONFIG)

  # --- the first ask (cases 1 and 2) ---

  test "1. onboarded 10 hours ago and never closed: not due yet, too new" do
    result = verdict(person(onboarded_ago: 10.hours))
    assert_not result.due?
    assert_equal :too_new, result.reason
    assert_equal NOW + 14.hours, result.due_since
  end

  test "2. onboarded 25 hours ago and never closed: due, and the window is the local date the first ask became due" do
    result = verdict(person(onboarded_ago: 25.hours))
    assert result.due?
    assert_equal :ok, result.reason
    assert_equal (NOW - 1.hour).to_date, result.window_date
    assert_not result.on_platform
  end

  test "the first ask is exactly first_ask_after_hours after onboarding" do
    assert_not verdict(person(onboarded_ago: 24.hours - 1.second)).due?
    assert verdict(person(onboarded_ago: 24.hours)).due?
  end

  # --- answering and dismissing (cases 5 to 10) ---

  test "5. answered 2 days 23 hours ago: not due" do
    result = verdict(person, state(last_answered_at: NOW - 2.days - 23.hours))
    assert_not result.due?
    assert_equal :not_due, result.reason
  end

  test "6. answered 3 days 1 hour ago: due, in the window of the local date of answered_at + 3 days" do
    answered = NOW - 3.days - 1.hour
    result = verdict(person, state(last_answered_at: answered))
    assert result.due?
    assert_equal (answered + 3.days).to_date, result.window_date
    assert_equal answered + 3.days, result.due_since
  end

  test "7 and 8. dismissed 2 days ago: not due; 3 days ago: due" do
    assert_not verdict(person, state(last_dismissed_at: NOW - 2.days, dismissals_in_a_row: 1)).due?
    assert verdict(person, state(last_dismissed_at: NOW - 3.days, dismissals_in_a_row: 1)).due?
  end

  test "9. three dismissals in a row stretch the wait to 7 days" do
    three = ->(ago) { state(last_dismissed_at: NOW - ago, dismissals_in_a_row: 3) }
    assert_not verdict(person, three.call(4.days)).due?
    assert_equal 7, verdict(person, three.call(4.days)).interval
    assert_not verdict(person, three.call(7.days - 1.hour)).due?
    assert verdict(person, three.call(7.days + 1.hour)).due?
    assert verdict(person, state(last_dismissed_at: NOW - 3.days, dismissals_in_a_row: 2)).due?, "two in a row is still the normal interval"
  end

  test "10. an answer after three dismissals resets the counters, so the interval is back to 3 days" do
    after_answer = state(last_dismissed_at: NOW - 5.days, dismissals_in_a_row: 0, last_answered_at: NOW - 3.days - 1.hour)
    result = verdict(person, after_answer)
    assert result.due?
    assert_equal 3, result.interval
  end

  test "the later of the answer and the dismissal starts the clock" do
    result = verdict(person, state(last_answered_at: NOW - 10.days, last_dismissed_at: NOW - 1.day, dismissals_in_a_row: 1))
    assert_not result.due?
  end

  # --- the Slack DM and the lapse (cases 11 and 12) ---

  test "11. a DM sent 1 day ago and not answered does not close the prompt: still due, same window" do
    answered = NOW - 5.days
    without_dm = verdict(person, state(last_answered_at: answered))
    with_dm = verdict(person, state(last_answered_at: answered, last_dm_sent_at: NOW - 1.day, dms_unanswered_in_a_row: 1))
    assert with_dm.due?
    assert_equal without_dm.window_date, with_dm.window_date
  end

  test "12. a DM sent 3 days 1 hour ago and still unanswered lapsed: the clock restarts at it, in a new window" do
    answered = NOW - 10.days
    sent = NOW - 3.days - 1.hour
    lapsed = verdict(person, state(last_answered_at: answered, last_dm_sent_at: sent, dms_unanswered_in_a_row: 1))
    assert lapsed.due?
    assert_equal sent + 3.days, lapsed.due_since
    assert_equal (sent + 3.days).to_date, lapsed.window_date
    assert_not_equal verdict(person, state(last_answered_at: answered)).window_date, lapsed.window_date
  end

  test "a DM sent before the last answer is history, not a lapse" do
    result = verdict(person, state(last_answered_at: NOW - 1.day, last_dm_sent_at: NOW - 6.days))
    assert_not result.due?
  end

  test "a person who never closed anything and ignored a DM is due again three days after it" do
    sent = NOW - 3.days - 1.hour
    result = verdict(person, state(last_dm_sent_at: sent, dms_unanswered_in_a_row: 1))
    assert result.due?
    assert_equal sent + 3.days, result.due_since
  end

  # --- on the platform (case 16) ---

  test "16. on the platform 23 hours 59 minutes ago is on the platform, 24 hours 1 minute ago is not" do
    assert verdict(person, state(last_seen_at: NOW - 23.hours - 59.minutes)).on_platform
    assert_not verdict(person, state(last_seen_at: NOW - 24.hours - 1.minute)).on_platform
    assert_not verdict(person, state(last_seen_at: nil)).on_platform
    assert_not verdict(person, nil).on_platform
  end

  # --- who (cases 21 and 22) ---

  test "21. staff, simulated players and listed testers are never due" do
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = "ident!tester"
    [ "sim!one", "ident!tester" ].each do |uid|
      result = verdict(person(uid: uid))
      assert_not result.due?, uid
      assert_equal :not_eligible, result.reason
      assert_nil result.window_date
    end
    assert_equal :not_eligible, verdict(User.new(hca_uid: "ident!fresh")).reason, "someone who has not finished onboarding is not asked"
  ensure
    ENV.delete("ANALYTICS_EXCLUDE_HCA_UIDS")
  end

  test "22. a blank or unknown time zone means UTC and never raises" do
    [ "", nil, "Nowhere/Land" ].each do |zone|
      result = verdict(person(onboarded_ago: 25.hours, zone: zone))
      assert result.due?, zone.inspect
      assert_equal (NOW - 1.hour).to_date, result.window_date, zone.inspect
    end
  end

  # --- case 23 ---

  test "23. a daylight saving change inside the three days does not move the clock, only the local window date follows the zone" do
    # New York falls back on 2026-11-01 at 02:00 EDT. 00:30 EDT that night is 04:30 UTC.
    answered = Time.utc(2026, 11, 1, 4, 30)
    user = person(onboarded_ago: 30.days, zone: "America/New_York")
    st = state(last_answered_at: answered)
    exact = answered + 72 * 3600
    assert_equal exact, verdict(user, st, now: exact).due_since
    assert_not verdict(user, st, now: exact - 1.minute).due?
    assert verdict(user, st, now: exact).due?
    # 04:30 UTC on the 4th is 23:30 EST on the 3rd: a calendar-day sum would have said the 4th at 00:30.
    assert_equal Date.new(2026, 11, 3), verdict(user, st, now: exact).window_date
  end

  test "the window date is the person's local date, not the UTC date" do
    answered = Time.utc(2026, 11, 8, 3) # 19:00 on the 7th in Los Angeles
    la = person(zone: "Pacific Time (US & Canada)")
    result = verdict(la, state(last_answered_at: answered), now: Time.utc(2026, 11, 12))
    assert_equal Date.new(2026, 11, 10), result.window_date # 03:00 UTC on the 11th is the 10th at 19:00 in Los Angeles
  end

  test "the window is stable while the prompt stays open" do
    st = state(last_answered_at: NOW - 4.days)
    assert_equal verdict(person, st, now: NOW).window_date, verdict(person, st, now: NOW + 2.days).window_date
  end

  test "ignored_in_a_row adds dismissals and unanswered DMs" do
    assert_equal 0, Nps::Cadence.ignored_in_a_row(nil)
    assert_equal 3, Nps::Cadence.ignored_in_a_row(state(dismissals_in_a_row: 1, dms_unanswered_in_a_row: 2))
  end
end
