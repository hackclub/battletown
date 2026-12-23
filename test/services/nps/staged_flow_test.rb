require "test_helper"
require_relative "../../support/nps_stages_helper"
require_relative "../../support/ships_test_support"

# Staged timing end to end at the service level: an ask is due, Orpheus is answered or sent away, /feedback is used, and the next ask waits out the gap.
# With the flag nps_stages off everything behaves as before (the original tests in this directory), only with the new columns filled in.
class Nps::StagedFlowTest < ActiveSupport::TestCase
  include NpsStagesHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 12, 15, 12)

  setup do
    @user = stage_player(onboarded: NOW - 20.days)
    Flipper.enable(:nps_stages)
  end

  def verdict(now: NOW)
    state = NpsState.find_by(user_id: @user.id)
    Nps::Cadence.verdict(@user, state: state, now: now, staged: Nps::Asks.staged?(@user), ask: (Nps::Asks.oldest_open(@user, now: now) if Nps::Asks.staged?(@user)))
  end

  def submit(score: 9, now: NOW, window: verdict(now: now).window_date, **texts)
    Nps::Submit.call(user: @user, score: score, source: "orpheus", window_date: window, now: now, **{ improve: "More bosses." }.merge(texts))
  end

  def dismiss(now: NOW) = Nps::Dismiss.call(user: @user, now: now)

  def state = NpsState.find_by!(user_id: @user.id)

  # --- no ask, nothing due ---

  test "with no open ask nothing is due, however long ago the player was onboarded" do
    assert_not verdict.due?
    assert_equal :no_ask, verdict.reason
    assert_equal :noop, dismiss.status
  end

  # --- "Not now" ---

  test "one dismissal closes the ask, and nothing is due until another stage opens and the gap has passed" do
    played = make_ask(@user, "played", opened_at: NOW - 1.hour)
    assert verdict.due?
    assert dismiss.dismissed?
    assert_equal [ "dismissed", NOW ], [ played.reload.outcome, played.closed_at ]
    assert_not verdict(now: NOW + 1.second).due?
    assert_not verdict(now: NOW + 30.days).due?, "the closed ask never comes back"

    stuck = make_ask(@user, "stuck", opened_at: NOW + 1.day)
    assert_not verdict(now: NOW + 2.days).due?, "the new stage opened inside the 7-day gap and waits"
    assert_not verdict(now: NOW + 7.days - 1.second).due?
    later = verdict(now: NOW + 7.days)
    assert later.due?
    assert_equal "stuck", later.stage
    assert_equal stuck, Nps::Asks.oldest_open(@user, now: NOW + 7.days)
  end

  test "dismissing again does nothing, and the dismissal is told with its stage" do
    make_ask(@user, "stuck", opened_at: NOW - 1.hour)
    assert dismiss.dismissed?
    assert_equal :noop, dismiss(now: NOW + 1.second).status
    assert_equal 1, state.dismissals_in_a_row
    event = AnalyticsEvent.find_by!(name: "nps_prompt_dismissed", user_id: @user.id)
    assert_equal "stuck", event.props["stage"]
  end

  test "a dismissal while the ask is still waiting out the gap is a no-op" do
    NpsState.create!(user: @user, last_answered_at: NOW - 1.day)
    make_ask(@user, "played", opened_at: NOW - 12.hours)
    assert_equal :noop, dismiss.status
  end

  # --- answering ---

  test "an answer closes the ask, stores its stage with the four numbers, and starts the gap" do
    played = make_ask(@user, "played", opened_at: NOW - 1.hour)
    project = make_project(@user)
    code(@user, Date.new(2026, 12, 14), 2 * HOUR)
    submit_ship(project)
    code(@user, Date.new(2026, 12, 13), HOUR)

    result = submit
    assert result.created?
    response = result.response
    assert_equal "played", response.stage
    assert_equal [ 3 * HOUR, 1, 20 ], [ response.counted_seconds, response.ships_submitted, response.days_since_onboarding ]
    assert_equal [ "answered", NOW ], [ played.reload.outcome, played.closed_at ]
    assert_equal NOW, state.last_answered_at
    assert_not verdict(now: NOW + 1.hour).due?
    event = AnalyticsEvent.find_by!(name: "nps_answered", user_id: @user.id)
    assert_equal "played", event.props["stage"]
  end

  test "answering the same window twice is `already`, and only the first closes the ask" do
    make_ask(@user, "played", opened_at: NOW - 1.hour)
    window = verdict.window_date
    assert submit(window: window).created?
    assert_equal :already, submit(window: window, now: NOW + 1.minute).status
  end

  test "an answer to a window that is not the open ask's is refused as stale and closes nothing" do
    ask = make_ask(@user, "played", opened_at: NOW - 1.hour)
    assert_equal :already, submit(window: Date.new(2026, 12, 1)).status
    assert_nil ask.reload.closed_at
  end

  test "a score for an ask that is still waiting out the gap is not taken as an answer to it" do
    NpsState.create!(user: @user, last_answered_at: NOW - 1.day)
    ask = make_ask(@user, "played", opened_at: NOW - 12.hours)
    assert_equal :already, submit(window: NOW.to_date).status
    assert_nil ask.reload.closed_at
  end

  test "only the oldest open ask is answered; the next one waits a gap" do
    played = make_ask(@user, "played", opened_at: NOW - 2.days)
    stuck = make_ask(@user, "stuck", opened_at: NOW - 1.day)
    assert_equal "played", verdict.stage
    assert submit.created?
    assert_equal "answered", played.reload.outcome
    assert_nil stuck.reload.closed_at
    assert_equal "stuck", verdict(now: NOW + 7.days).stage
    assert_not verdict(now: NOW + 6.days).due?
  end

  # --- /feedback ---

  test "an answer on /feedback while an ask is open counts as answering it, even while the ask is waiting" do
    NpsState.create!(user: @user, last_answered_at: NOW - 2.days)
    waiting = make_ask(@user, "stuck", opened_at: NOW - 1.day)
    result = Nps::Feedback.call(user: @user, score: "7", improve: "Faster sync.", now: NOW)
    assert result.created?
    assert_equal "stuck", result.response.stage
    assert_equal NOW.to_date, result.response.prompt_window_date, "a /feedback answer never takes the ask's own window"
    assert_equal [ "answered", NOW ], [ waiting.reload.outcome, waiting.closed_at ]
    assert_equal "link", result.response.source
  end

  test "an answer on /feedback with no open ask has no stage, but still stores the numbers" do
    result = Nps::Feedback.call(user: @user, score: "7", improve: "Faster sync.", now: NOW)
    assert_nil result.response.stage
    assert_equal [ 0, 0, 20 ], [ result.response.counted_seconds, result.response.ships_submitted, result.response.days_since_onboarding ]
    assert_nil AnalyticsEvent.find_by!(name: "nps_answered", user_id: @user.id).props["stage"]
  end

  test "the second answer of a day moves the numbers and keeps the stage of the ask it answered" do
    make_ask(@user, "played", opened_at: NOW - 1.hour)
    assert submit.created?
    later = Nps::Feedback.call(user: @user, score: "4", improve: "Slower.", now: NOW + 1.hour)
    assert later.updated?
    assert_equal "played", later.response.reload.stage
    assert_equal 4, later.response.score
  end

  # --- the flag is off ---

  test "with the flag off the original clock decides, asks are left alone, and the answer has no stage but has the numbers" do
    Flipper.disable(:nps_stages)
    ask = make_ask(@user, "played", opened_at: NOW - 1.hour)
    original = Nps::Cadence.verdict(@user, state: nil, now: NOW)
    assert original.due?, "onboarded 20 days ago and never asked: the 24-hour first ask is due"

    result = Nps::Submit.call(user: @user, score: 8, improve: "Nice.", source: "orpheus", window_date: original.window_date, now: NOW)
    assert result.created?
    assert_nil result.response.stage
    assert_equal [ 0, 0, 20 ], [ result.response.counted_seconds, result.response.ships_submitted, result.response.days_since_onboarding ]
    assert_nil ask.reload.closed_at, "the ask is not touched while the flag is off"
    assert_nil AnalyticsEvent.find_by!(name: "nps_answered", user_id: @user.id).props["stage"]
  end

  test "with the flag off a dismissal restarts the 3-day clock and leaves the ask open" do
    Flipper.disable(:nps_stages)
    ask = make_ask(@user, "played", opened_at: NOW - 1.hour)
    assert dismiss.dismissed?
    assert_nil ask.reload.closed_at
    assert_not Nps::Cadence.verdict(@user, state: state, now: NOW + 2.days).due?
    assert Nps::Cadence.verdict(@user, state: state, now: NOW + 3.days).due?
    assert_nil AnalyticsEvent.find_by!(name: "nps_prompt_dismissed", user_id: @user.id).props["stage"]
  end

  test "/feedback with the flag off keeps taking the prompt window of the original cadence" do
    Flipper.disable(:nps_stages)
    ask = make_ask(@user, "played", opened_at: NOW - 1.hour)
    result = Nps::Feedback.call(user: @user, score: "9", improve: "Good.", now: NOW)
    assert_equal Nps::Cadence.verdict(@user, state: nil, now: NOW).window_date, result.response.prompt_window_date
    assert_nil result.response.stage
    assert_nil ask.reload.closed_at
  end
end
