require "test_helper"

# Nps::Cadence.verdict with staged timing (`staged: true`): still pure. Every case builds its own unsaved user, state and ask and passes `now` in.
class Nps::CadenceStagedTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 12, 15, 12)
  CONFIG = Nps::Config.current

  Ask = Struct.new(:stage, :opened_at)

  def person(zone: "UTC") = User.new(hca_uid: "ident!staged", onboarded_at: NOW - 10.days, time_zone: zone)

  def ask(opened_ago, stage: "played") = Ask.new(stage, NOW - opened_ago)

  def verdict(ask, state: nil, now: NOW, user: person) = Nps::Cadence.verdict(user, state: state, now: now, config: CONFIG, staged: true, ask: ask)

  test "no open ask means nothing is due, whatever the state says" do
    result = verdict(nil, state: NpsState.new(last_answered_at: NOW - 30.days))
    assert_not result.due?
    assert_equal :no_ask, result.reason
    assert_nil result.window_date
    assert_nil result.stage
  end

  test "an ask that opened with no earlier answer is due at once, in the window of its opening date, and says its stage" do
    result = verdict(ask(1.hour, stage: "stuck"))
    assert result.due?
    assert_equal :ok, result.reason
    assert_equal (NOW - 1.hour).to_date, result.window_date
    assert_equal NOW - 1.hour, result.due_since
    assert_equal "stuck", result.stage
  end

  test "the gap: an ask that opens inside the 7 days after an answer waits until they end" do
    answered = NOW - 2.days
    state = NpsState.new(last_answered_at: answered)
    waiting = verdict(ask(1.day), state: state)
    assert_not waiting.due?
    assert_equal :not_due, waiting.reason
    assert_equal answered + 7.days, waiting.due_since
    assert_equal (answered + 7.days).to_date, waiting.window_date

    assert_not verdict(ask(1.day), state: state, now: answered + 7.days - 1.second).due?
    assert verdict(ask(1.day), state: state, now: answered + 7.days).due?
  end

  test "a dismissal opens the gap the same way an answer does, and the later of the two counts" do
    state = NpsState.new(last_answered_at: NOW - 20.days, last_dismissed_at: NOW - 3.days)
    result = verdict(ask(10.days), state: state)
    assert_not result.due?
    assert_equal NOW - 3.days + 7.days, result.due_since
  end

  test "an ask that opens after the gap has ended is due at its own opening time" do
    result = verdict(ask(1.hour), state: NpsState.new(last_answered_at: NOW - 30.days))
    assert result.due?
    assert_equal NOW - 1.hour, result.due_since
  end

  test "the window is the person's local date, and stays the same as time passes" do
    sydney = person(zone: "Australia/Sydney") # UTC+11 in December
    opened = Time.utc(2026, 12, 14, 20) # 07:00 on the 15th in Sydney
    early = verdict(Ask.new("played", opened), user: sydney, now: opened + 1.minute)
    late = verdict(Ask.new("played", opened), user: sydney, now: opened + 5.days)
    assert_equal Date.new(2026, 12, 15), early.window_date
    assert_equal early.window_date, late.window_date, "an ask keeps one window for as long as it is open"
  end

  test "two asks of one person never share a window: the second is due at least a gap after the first one was closed" do
    first = verdict(ask(3.days))
    closed_at = first.due_since + 1.hour
    second = verdict(ask(2.days, stage: "stuck"), state: NpsState.new(last_answered_at: closed_at))
    assert_operator second.window_date, :>=, (closed_at + 7.days).to_date
    assert_not_equal first.window_date, second.window_date
  end

  test "someone who is not a participant is never due" do
    result = verdict(ask(1.hour), user: User.new(hca_uid: "ident!new", time_zone: "UTC"))
    assert_not result.due?
    assert_equal :not_eligible, result.reason
  end

  test "the original clock is untouched: no staged argument, the same verdict" do
    result = Nps::Cadence.verdict(person, state: nil, now: NOW, config: CONFIG)
    assert result.due?
    assert_nil result.stage
    assert_equal %i[due reason window_date due_since interval], Nps::Cadence::Verdict.members
  end
end
