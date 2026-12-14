require "test_helper"

# One answer, from the in-app prompt: idempotent, race-safe, never double-counted, always restarts the clock, and merged into the person's
# entry for the day when they already wrote one on the /feedback page.
class Nps::SubmitTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 11, 12, 12)

  setup do
    @user = users(:onboarded) # onboarded 2026-11-10, so the first ask was due on 2026-11-11
    @window = Date.new(2026, 11, 11)
  end

  # A score needs some text, so an answer with none given gets a line in "How can we improve?". Pass `improve: nil` to send no text at all.
  def submit(score: 9, source: "orpheus", window: @window, now: NOW, user: @user, **texts)
    texts = { improve: "More bosses." } if texts.empty?
    Nps::Submit.call(user: user, score: score, source: source, window_date: window, now: now, **texts)
  end

  def state = NpsState.find_by!(user_id: @user.id)

  # The i-th answer in a chain of answers given the moment each prompt is due: [window date, time]. The first prompt opened a day after
  # onboarding; every later one three days after the answer before it.
  def prompt(index) = index.zero? ? [ @window, NOW ] : [ (NOW + (3 * index).days).to_date, NOW + (3 * index).days ]

  # --- the happy path ---

  test "an answer to the due prompt is saved with its source, answers and time, and the person's 3-day clock restarts" do
    NpsState.create!(user: @user, dismissals_in_a_row: 2)
    result = submit(doing_well: "The bosses.", improve: "More shop items.")
    assert result.created?
    row = NpsResponse.sole
    assert_equal [ @user.id, 9, "orpheus", @window, NOW, "The bosses.", "More shop items.", nil ],
                 [ row.user_id, row.score, row.source, row.prompt_window_date, row.answered_at, row.doing_well, row.improve, row.comment ]
    assert_equal [ NOW, 0 ], [ state.last_answered_at, state.dismissals_in_a_row ]
    assert_not Nps::Cadence.verdict(@user, state: state, now: NOW + 2.days).due?
    assert Nps::Cadence.verdict(@user, state: state, now: NOW + 3.days).due?
  end

  test "a score needs text in at least one box: either answer on its own is fine, none (or only spaces) is refused with nothing saved" do
    [ { improve: nil }, { doing_well: "  ", improve: "\n" } ].each do |texts|
      result = submit(score: 1, **texts)
      assert result.invalid?
      assert_equal [ Nps::Submit::FEEDBACK_MESSAGE ], result.errors
    end
    assert_equal 0, NpsResponse.count
    assert_nil NpsState.find_by(user_id: @user.id)&.last_answered_at, "a refused score does not restart the clock"
    assert submit(score: 1, doing_well: "The bosses.").created?
    window, at = prompt(1)
    assert submit(score: 7, window: window, now: at, improve: "Faster pages.").created?
    assert_equal [ [ 1, "The bosses.", nil ], [ 7, nil, "Faster pages." ] ], NpsResponse.order(:score).pluck(:score, :doing_well, :improve)
  end

  test "the two in-app channels may be the source; an unknown one, and the retired Slack link, are refused" do
    %w[orpheus strip].each_with_index { |source, i| assert submit(source: source, window: prompt(i)[0], now: prompt(i)[1]).created? }
    assert_equal %w[orpheus strip], NpsResponse.order(:id).pluck(:source)
    assert submit(source: "carrier_pigeon").invalid?
    assert submit(source: "slack_dm").invalid?, "the Slack link survey is gone: no new answer can be recorded as slack_dm"
    assert_equal 2, NpsResponse.count
  end

  test "an older answer from the Slack link survey stays a valid row" do
    row = NpsResponse.create!(user: @user, score: 0, source: "slack_dm", answered_at: NOW - 30.days, prompt_window_date: Date.new(2026, 10, 12))
    assert row.persisted?
    assert_equal [ "slack_dm" ], NpsResponse.pluck(:source)
  end

  test "the analytics event carries the score, band, source and whether there was text, never the text" do
    submit(score: 4, doing_well: "SECRET-WORDS")
    event = assert_tracked(:nps_answered, score: 4, band: "detractor", source: "orpheus", has_comment: true)
    assert_no_match(/SECRET/, event.to_json)
  end

  # --- idempotent (10.2) ---

  test "a double click is one row, one clock restart and one analytics event" do
    assert submit(score: 8, improve: "More bosses.").created?
    second = submit(score: 1, now: NOW + 5.seconds, improve: "More bosses.")
    assert second.already?
    assert_equal [ [ 8, "More bosses." ] ], NpsResponse.pluck(:score, :improve)
    assert_equal 1, AnalyticsEvent.where(name: "nps_answered").count
    assert_equal NOW, state.last_answered_at
  end

  test "a second tab's answer to a prompt that was already answered is already: its score is dropped, its text kept in the day's entry" do
    assert submit(score: 8, doing_well: "The bosses.").created?
    second = submit(score: 3, now: NOW + 1.minute, improve: "The map is confusing.")
    assert second.already?
    assert_equal [ [ 8, "The bosses.", "The map is confusing." ] ], NpsResponse.pluck(:score, :doing_well, :improve)
    assert_equal NOW, state.last_answered_at, "the dropped score does not restart the clock"
    assert_equal 1, AnalyticsEvent.where(name: "nps_answered").count
  end

  test "a window that already has a score is already, even on another day" do
    NpsResponse.create!(user: @user, score: 5, answered_at: NOW - 1.day, prompt_window_date: @window)
    assert submit(score: 1).already?
    assert_equal [ 5 ], NpsResponse.scored.pluck(:score), "the score is dropped (its text is kept as today's feedback)"
  end

  test "a lost race on the day index merges into the entry that won, instead of losing the answer" do
    winner = NpsResponse.create!(user: @user, score: nil, improve: "Faster pages.", source: "link", answered_at: NOW - 1.minute, prompt_window_date: NOW.to_date)
    result = nil
    original = NpsResponse.method(:find_by)
    calls = 0
    stub_method(NpsResponse, :find_by, ->(*args, **kwargs) { (calls += 1) == 1 ? nil : original.call(*args, **kwargs) }) do # the first look misses it
      result = submit(score: 6, improve: "More bosses.")
    end
    assert result.updated?
    assert_equal [ 6, "Faster pages. / More bosses.", "orpheus" ], winner.reload.then { |row| [ row.score, row.improve, row.source ] }
    assert_equal 1, NpsResponse.count
  end

  # --- one entry per day ---

  test "an older entry of words only from earlier today is merged into: the text is added to its box, the score and source come from Orpheus" do
    NpsResponse.create!(user: @user, source: "link", answered_at: NOW - 2.hours, prompt_window_date: NOW.to_date, doing_well: "The bosses.", improve: "Faster pages.") # an older entry of words only

    result = submit(score: 9, improve: "More shop items.")
    assert result.updated?
    row = NpsResponse.sole
    assert_equal [ 9, "orpheus", @window, NOW, NOW.to_date, "The bosses.", "Faster pages. / More shop items." ],
                 [ row.score, row.source, row.prompt_window_date, row.answered_at, row.answered_on, row.doing_well, row.improve ]
    assert_equal [ NOW, 0 ], [ state.last_answered_at, state.dismissals_in_a_row ]
    assert_tracked(:nps_answered, score: 9, source: "orpheus", has_comment: true)
  end

  test "an answer on another local day is a new entry, and the local day follows the person's time zone" do
    @user.update_columns(time_zone: "Pacific Time (US & Canada)")
    NpsResponse.create!(user: @user, source: "link", improve: "Late night feedback.", answered_at: Time.utc(2026, 11, 12, 7, 30), prompt_window_date: Date.new(2026, 11, 11)) # 23:30 on the 11th in California
    submit(score: 7, now: Time.utc(2026, 11, 12, 8, 30)) # 00:30 on the 12th there
    assert_equal [ [ Date.new(2026, 11, 11), nil ], [ Date.new(2026, 11, 12), 7 ] ], NpsResponse.order(:answered_on).pluck(:answered_on, :score)
  end

  test "an Orpheus answer that would overfill a box today is refused with a plain message and saves nothing, not even the score" do
    NpsResponse.create!(user: @user, score: nil, improve: "x" * 1800, source: "link", answered_at: NOW - 1.hour, prompt_window_date: NOW.to_date)
    result = submit(score: 8, improve: "y" * 250)
    assert result.invalid?
    assert_equal [ Nps::DayEntry::FULL_MESSAGE ], result.errors
    assert_equal "That box is full for today. Clear it to send the rest.", Nps::DayEntry::FULL_MESSAGE
    assert_nil NpsResponse.sole.score
    assert_nil NpsState.find_by(user_id: @user.id)&.last_answered_at
    assert submit(score: 8, improve: "y" * 197).updated?, "exactly up to the limit is fine"
    assert_equal 2000, NpsResponse.sole.improve.length
  end

  test "an answer in one tab and a dismissal in the other: the first closes the prompt and the loser does nothing" do
    assert submit.created?
    assert Nps::Dismiss.call(user: @user, now: NOW + 1.second).then { |r| r.status == :noop }
    assert_equal 0, state.dismissals_in_a_row

    other = users(:new_user)
    other.update_columns(onboarded_at: Time.utc(2026, 11, 10, 12))
    Nps::Dismiss.call(user: other, now: NOW)
    assert Nps::Submit.call(user: other, score: 5, source: "orpheus", window_date: @window, now: NOW + 1.second, improve: "More bosses.").already?
    assert_empty NpsResponse.where(user_id: other.id), "the loser's score is dropped, and with no scored entry today its words are not kept either"
  end

  # --- which window ---

  test "a prompt that is not due is already: no score is stored, nothing is written without a scored entry today, and the clock is left alone" do
    NpsState.create!(user: @user, last_answered_at: NOW - 1.day)
    assert submit.already?
    assert_equal 0, NpsResponse.count
    assert_equal NOW - 1.day, state.last_answered_at
  end

  test "a stale form after today's score adds its words to that entry and keeps its score: never words without a score" do
    assert submit(score: 8, improve: "More bosses.").created?
    assert Nps::Submit.call(user: @user, score: 3, source: "orpheus", window_date: @window, now: NOW + 1.minute, improve: "And a map.").already?
    row = NpsResponse.sole
    assert_equal [ 8, "More bosses. / And a map." ], [ row.score, row.improve ]
    assert_equal NOW, state.last_answered_at
  end

  test "a stale form cannot answer a later window, and a made-up window cannot answer this one" do
    assert submit(window: @window - 3).already?
    assert submit(window: @window + 3).already?
    assert_equal 0, NpsResponse.scored.count
  end

  test "someone who dismissed the prompt cannot answer it from an old form, only after the next one opens" do
    Nps::Dismiss.call(user: @user, now: NOW - 1.minute)
    assert submit.already?
    assert submit(window: Date.new(2026, 11, 15), now: NOW - 1.minute + 3.days).created?
  end

  # --- validation ---

  test "new answers must be a whole number from 1 to 10: 0 (the old scale's first box) and 11 are refused" do
    [ 0, "0", 11, -1, "abc", "", "5.5", "1e1", "05", "010", nil, [ "9" ], 7.5, " 3" ].each do |score|
      result = submit(score: score)
      assert result.invalid?, score.inspect
      assert_includes result.errors, Nps::Submit::SCORE_MESSAGE
    end
    %w[1 5 10].each_with_index { |score, i| assert submit(score: score, window: prompt(i)[0], now: prompt(i)[1]).created?, score }
    assert_equal [ 1, 5, 10 ], NpsResponse.order(:score).pluck(:score)
    assert_equal "Pick a number from 1 to 10.", Nps::Submit::SCORE_MESSAGE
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

  test "both answers blank is refused" do
    assert submit(doing_well: "", improve: nil).invalid?
    assert_equal 0, NpsResponse.count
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
