require "test_helper"

# One answer, every channel: idempotent, race-safe, never double-counted, and always restarts the clock.
class Nps::SubmitTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 11, 12, 12)

  setup do
    @user = users(:onboarded) # onboarded 2026-11-10, so the first ask was due on 2026-11-11
    @window = Date.new(2026, 11, 11)
  end

  def submit(score: 9, source: "orpheus", window: @window, now: NOW, user: @user, **texts)
    Nps::Submit.call(user: user, score: score, source: source, window_date: window, now: now, **texts)
  end

  def state = NpsState.find_by!(user_id: @user.id)

  # The i-th answer in a chain of answers given the moment each prompt is due: [window date, time]. The first prompt opened a day after
  # onboarding; every later one three days after the answer before it.
  def prompt(index) = index.zero? ? [ @window, NOW ] : [ (NOW + (3 * index).days).to_date, NOW + (3 * index).days ]

  # --- the happy path ---

  test "an answer to the due prompt is saved with its source, answers and time, and the person's 3-day clock restarts" do
    NpsState.create!(user: @user, dismissals_in_a_row: 2, dms_unanswered_in_a_row: 2)
    result = submit(doing_well: "The bosses.", improve: "More shop items.")
    assert result.created?
    row = NpsResponse.sole
    assert_equal [ @user.id, 9, "orpheus", @window, NOW, "The bosses.", "More shop items.", nil ],
                 [ row.user_id, row.score, row.source, row.prompt_window_date, row.answered_at, row.doing_well, row.improve, row.comment ]
    assert_equal [ NOW, 0, 0 ], [ state.last_answered_at, state.dismissals_in_a_row, state.dms_unanswered_in_a_row ]
    assert_not Nps::Cadence.verdict(@user, state: state, now: NOW + 2.days).due?
    assert Nps::Cadence.verdict(@user, state: state, now: NOW + 3.days).due?
  end

  test "a score alone is fine, and so is either answer on its own" do
    assert submit(score: 0).created?
    window, at = prompt(1)
    assert submit(score: 7, window: window, now: at, improve: "Faster pages.").created?
    assert_equal [ 0, 7 ], NpsResponse.order(:score).pluck(:score)
    assert_nil NpsResponse.find_by(score: 0).doing_well
    assert_equal [ nil, "Faster pages." ], NpsResponse.find_by(score: 7).then { |row| [ row.doing_well, row.improve ] }
  end

  test "every channel may be the source, and an unknown one is refused" do
    %w[orpheus strip].each_with_index { |source, i| assert submit(source: source, window: prompt(i)[0], now: prompt(i)[1]).created? }
    assert_equal %w[orpheus strip], NpsResponse.order(:id).pluck(:source)
    assert submit(source: "carrier_pigeon").invalid?
  end

  test "a person from the Slack link answers and is recorded as slack_dm" do
    assert submit(source: "slack_dm").created?
    assert_equal "slack_dm", NpsResponse.sole.source
  end

  test "the analytics event carries the score, band, source and whether there was text, never the text" do
    submit(score: 4, doing_well: "SECRET-WORDS")
    event = assert_tracked(:nps_answered, score: 4, band: "detractor", source: "orpheus", has_comment: true)
    assert_no_match(/SECRET/, event.to_json)
  end

  # --- idempotent (10.2) ---

  test "a double click is one row, one clock restart and one analytics event" do
    assert submit(score: 8).created?
    second = submit(score: 1, now: NOW + 5.seconds)
    assert second.already?
    assert_equal [ 8 ], NpsResponse.pluck(:score)
    assert_equal 1, AnalyticsEvent.where(name: "nps_answered").count
    assert_equal NOW, state.last_answered_at
  end

  test "a lost race on the unique index is the same already answered" do
    NpsResponse.create!(user: @user, score: 5, answered_at: NOW - 1.minute, prompt_window_date: @window)
    result = nil
    stub_method(NpsResponse, :exists?, ->(*, **) { false }) { result = submit(score: 1) }
    assert result.already?
    assert_equal [ 5 ], NpsResponse.pluck(:score)
  end

  test "an answer in one tab and a dismissal in the other: the first closes the prompt and the loser does nothing" do
    assert submit.created?
    assert Nps::Dismiss.call(user: @user, now: NOW + 1.second).then { |r| r.status == :noop }
    assert_equal 0, state.dismissals_in_a_row

    other = users(:new_user)
    other.update_columns(onboarded_at: Time.utc(2026, 11, 10, 12))
    Nps::Dismiss.call(user: other, now: NOW)
    assert Nps::Submit.call(user: other, score: 5, source: "orpheus", window_date: @window, now: NOW + 1.second).already?
    assert_equal 0, NpsResponse.where(user_id: other.id).count
  end

  # --- which window (the in-app channels) ---

  test "a prompt that is not due is already: nothing is stored" do
    NpsState.create!(user: @user, last_answered_at: NOW - 1.day)
    assert submit.already?
    assert_equal 0, NpsResponse.count
  end

  test "a stale form cannot answer a later window, and a made-up window cannot answer this one" do
    assert submit(window: @window - 3).already?
    assert submit(window: @window + 3).already?
    assert_equal 0, NpsResponse.count
  end

  test "someone who dismissed the prompt cannot answer it from an old form, only after the next one opens" do
    Nps::Dismiss.call(user: @user, now: NOW - 1.minute)
    assert submit.already?
    assert submit(window: Date.new(2026, 11, 15), now: NOW - 1.minute + 3.days).created?
  end

  # --- the Slack link (any window of its lifetime, once) ---

  test "an older link still works once, and restarts the clock" do
    assert submit(source: "slack_dm", window: @window - 5, now: NOW).created?
    assert_equal NOW, state.last_answered_at
  end

  test "once the person answered by any channel since the prompt opened, the link is already answered" do
    assert submit.created?
    assert submit(source: "slack_dm", score: 2, window: @window, now: NOW + 1.hour).already?
    assert submit(source: "slack_dm", score: 2, window: @window + 1, now: NOW + 1.hour).already?, "a prompt that opened before the answer"
    assert_equal 1, NpsResponse.count
  end

  test "a person who dismissed Orpheus can still answer through an old DM link once, and it counts as an answer" do
    Nps::Dismiss.call(user: @user, now: NOW - 1.hour)
    assert submit(source: "slack_dm", window: @window, now: NOW).created?
    assert_equal 0, state.dismissals_in_a_row
  end

  # --- validation ---

  test "scores must be a whole number from 0 to 10" do
    [ 11, -1, "abc", "", "5.5", "1e1", "05", nil, [ "9" ], 7.5, " 3" ].each do |score|
      result = submit(score: score)
      assert result.invalid?, score.inspect
      assert_includes result.errors, Nps::Submit::SCORE_MESSAGE
    end
    %w[0 5 10].each_with_index { |score, i| assert submit(score: score, window: prompt(i)[0], now: prompt(i)[1]).created?, score }
    assert_equal [ 0, 5, 10 ], NpsResponse.order(:score).pluck(:score)
  end

  test "each answer is 300 characters at most, counted after cleaning" do
    assert submit(doing_well: "x" * 301).invalid?
    assert submit(improve: "x" * 301).invalid?
    assert_includes submit(improve: "x" * 301).errors, Nps::Submit::TEXT_MESSAGE
    assert_equal 0, NpsResponse.count
    assert submit(doing_well: "x" * 300, improve: "y" * 300).created?
  end

  test "text is plain: control characters become spaces, whitespace is squished, blank is nothing, markup stays text" do
    assert submit(doing_well: "  <b>hi</b>\n\n  & bye\u0000 ", improve: " \n\t ").created?
    row = NpsResponse.sole
    assert_equal "<b>hi</b> & bye", row.doing_well
    assert_nil row.improve
  end

  test "both answers blank is allowed" do
    assert submit(doing_well: "", improve: nil).created?
  end

  test "an invalid answer stores nothing and leaves the clock alone" do
    submit(score: "x")
    assert_equal 0, NpsResponse.count
    assert_nil NpsState.find_by(user_id: @user.id)&.last_answered_at
  end

  # --- privacy ---

  test "the response row has no email or address column: it is read from the user when needed" do
    assert_empty NpsResponse.column_names.grep(/email|address|slack|name\z/)
  end
end
