require "test_helper"

# Feedback from the /feedback page: a score and text, both required, one entry per person per local day, and nothing recorded for people
# who are not measured.
class Nps::FeedbackTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 11, 12, 12)

  setup do
    @user = users(:onboarded) # onboarded 2026-11-10, so the first ask was due on 2026-11-11 and is due now
    @window = Date.new(2026, 11, 11)
  end

  def feedback(now: NOW, user: @user, **answer) = Nps::Feedback.call(user: user, now: now, **answer)

  def state = NpsState.find_by(user_id: @user.id)

  # Answered a day ago, so no prompt is due for two more days.
  def answered_recently! = NpsState.for_user(@user).update!(last_answered_at: NOW - 1.day)

  # --- a score and text, always ---

  test "with no prompt due a score and text are saved as the day's entry from the link: its window is the local date and the clock restarts" do
    answered_recently!
    result = feedback(score: "9", doing_well: "The bosses.", improve: "Faster pages.")
    assert result.created?
    row = NpsResponse.sole
    assert_equal [ 9, "link", "The bosses.", "Faster pages.", NOW, NOW.to_date, NOW.to_date ],
                 [ row.score, row.source, row.doing_well, row.improve, row.answered_at, row.answered_on, row.prompt_window_date ]
    assert_equal NOW, state.last_answered_at
    assert_equal 1, AnalyticsEvent.where(name: "nps_answered").count
  end

  test "text alone or a score alone is refused, saying what is missing, and nothing is saved" do
    [ false, true ].each do |recent|
      answered_recently! if recent
      assert_equal [ Nps::Feedback::SCORE_MESSAGE ], feedback(improve: "More shop items.").errors
      assert_equal [ Nps::Feedback::TEXT_REQUIRED_MESSAGE ], feedback(score: "9").errors
      assert_equal [ Nps::Feedback::SCORE_MESSAGE ], feedback.errors, "nothing at all: the score is asked first"
    end
    assert_equal 0, NpsResponse.count
  end

  # --- the score while a prompt is due ---

  test "while a prompt is due the score is taken: it answers that window, restarts the clock and is an nps_answered event from the link" do
    NpsState.create!(user: @user, dismissals_in_a_row: 2)
    assert_equal @window, Nps::Feedback.asked_window(@user, state, now: NOW)

    result = feedback(score: "8", doing_well: "The bosses.")
    assert result.created?
    assert_equal [ 8, "link", @window ], NpsResponse.sole.then { |row| [ row.score, row.source, row.prompt_window_date ] }
    assert_equal [ NOW, 0 ], [ state.reload.last_answered_at, state.dismissals_in_a_row ]
    assert_tracked(:nps_answered, score: 8, band: "passive", source: "link", has_comment: true)

    assert_nil Nps::Feedback.asked_window(@user, state, now: NOW + 1.minute), "no more score asked: not due"
    assert Nps::Submit.call(user: @user, score: 3, source: "orpheus", window_date: @window, now: NOW + 1.minute, improve: "More bosses.").already?,
           "Orpheus cannot answer it again"
  end

  test "a bad score is refused, and so is a good one with no text (spaces are not text), with nothing saved; a score with text is taken" do
    [ "0", "11", "abc", "5.5" ].each do |score|
      assert_equal [ Nps::Submit::SCORE_MESSAGE ], feedback(score: score, improve: "Words.").errors, score
    end
    assert_equal [ Nps::Feedback::TEXT_REQUIRED_MESSAGE ], feedback(score: "10").errors
    assert_equal [ Nps::Feedback::TEXT_REQUIRED_MESSAGE ], feedback(score: "10", doing_well: " ", improve: "\n").errors, "spaces are not text"
    assert_equal 0, NpsResponse.count
    assert_nil state&.last_answered_at, "a refused score does not restart the clock"
    assert feedback(score: "10", doing_well: "The bosses.").created?
    assert_equal [ [ 10, "The bosses.", nil ] ], NpsResponse.pluck(:score, :doing_well, :improve)
  end

  # --- one entry per day ---

  test "a later send the same day is added to the day's entry: each box gets the new text at its end, and the newest score wins" do
    answered_recently!
    feedback(score: "7", doing_well: "The bosses.", now: NOW - 3.hours)
    result = feedback(score: "9", doing_well: "The music.", improve: "Faster pages.")
    assert result.updated?
    row = NpsResponse.sole
    assert_equal [ 9, "The bosses. / The music.", "Faster pages." ], [ row.score, row.doing_well, row.improve ]
    assert_equal [ NOW, NOW, NOW, NOW ], [ row.answered_at, row.text_written_at, row.text_added_at, row.last_answer_at ], "the new score moves the times"
  end

  test "text added later the same day (after the prompt was answered) leaves the score's time alone, so the stats and the clock keep the day it was given" do
    @user.update_columns(time_zone: "Pacific Time (US & Canada)")
    scored_at = Time.utc(2026, 11, 12, 23, 30) # 15:30 on the 12th in California
    assert feedback(score: "9", doing_well: "The bosses.", now: scored_at).created?
    # Orpheus's stale form for the answered prompt: its score is dropped, its text is kept (00:30 UTC on the 13th, still the 12th there)
    assert Nps::Submit.call(user: @user, score: 4, source: "orpheus", window_date: @window, now: scored_at + 1.hour, improve: "Faster pages.").already?
    row = NpsResponse.sole
    assert_equal [ 9, scored_at, scored_at + 1.hour ], [ row.score, row.answered_at, row.last_answer_at ]
    assert_equal scored_at, state.last_answered_at
    assert_equal({ Date.new(2026, 11, 12) => 1 }, NpsResponse.scored.pluck(:answered_at).map { |time| time.utc.to_date }.tally,
                 "the score stays on the UTC day it was given")
    assert_equal scored_at, NpsResponse.scored.group(:user_id).maximum(:answered_at)[@user.id], "what Nps::BackfillStates reads"
  end

  test "a later text that changes nothing (the same words, from a stale Orpheus form) writes nothing and asks Airtable for nothing" do
    feedback(score: "8", improve: "Faster pages.", now: NOW - 1.hour)
    push = NpsAirtablePush.create!(nps_response: NpsResponse.sole, status: "sent", airtable_record_id: "recDay", sent_at: NOW - 1.hour)
    before = NpsResponse.sole.attributes
    assert Nps::Submit.call(user: @user, score: 5, source: "orpheus", window_date: @window, now: NOW, improve: "Faster pages.").already?
    assert_equal before, NpsResponse.sole.attributes
    assert_nil push.reload.update_requested_at
  end

  test "after Orpheus took a score today, feedback is added to that entry and its newest score wins" do
    assert Nps::Submit.call(user: @user, score: 6, source: "strip", window_date: @window, now: NOW - 1.hour, improve: "More bosses.").created?
    assert feedback(score: "10", improve: "And a map.").updated?
    row = NpsResponse.sole
    assert_equal [ 10, "link", NOW.to_date, "More bosses. / And a map." ], [ row.score, row.source, row.prompt_window_date, row.improve ]
    assert_equal NOW, state.last_answered_at
    assert_equal 2, AnalyticsEvent.where(name: "nps_answered").count
  end

  test "the same words sent twice in a row (a double click) are kept once" do
    answered_recently!
    2.times { feedback(score: "8", improve: "More bosses.") }
    assert_equal "More bosses.", NpsResponse.sole.improve
    feedback(score: "8", improve: "Bosses.")
    assert_equal "More bosses. / Bosses.", NpsResponse.sole.improve, "a different answer that ends the same way is still added"
  end

  test "each send is 300 characters a box at most, and a box is full at 2000 for the day: then a plain message and nothing saved" do
    answered_recently!
    assert_equal [ Nps::Submit::TEXT_MESSAGE ], feedback(score: "8", improve: "x" * 301).errors
    6.times { |i| assert feedback(score: "8", improve: i.to_s * 300, doing_well: "Fine #{i}.").saved? } # 6 x 300 + 5 joiners = 1815
    result = feedback(score: "8", improve: "y" * 200, doing_well: "Seven.")
    assert_equal [ Nps::DayEntry::FULL_MESSAGE ], result.errors
    row = NpsResponse.sole
    assert_equal [ 1815, "Fine 5." ], [ row.improve.length, row.doing_well.split(" / ").last ]
    assert feedback(score: "8", doing_well: "Still room here.").updated?, "the other box still takes text"
    assert feedback(score: "8", improve: "z" * 182).updated?
    assert_equal 2000, NpsResponse.sole.improve.length
  end

  test "the newest score wins when a day's entry is given a second one" do
    state = NpsState.for_user(@user)
    NpsState.transaction do
      Nps::DayEntry.write(user: @user, state: state, score: 9, texts: { doing_well: nil, improve: "A." }, source: "orpheus", window_date: @window, now: NOW - 1.hour)
      Nps::DayEntry.write(user: @user, state: state, score: 4, texts: { doing_well: nil, improve: nil }, source: "link", window_date: @window + 3, now: NOW)
    end
    row = NpsResponse.sole
    assert_equal [ 4, "link", @window + 3, "A.", NOW ], [ row.score, row.source, row.prompt_window_date, row.improve, row.answered_at ]
    assert_equal NOW, state.reload.last_answered_at
    assert_equal [ 9, 4 ], AnalyticsEvent.where(name: "nps_answered").order(:id).map { |event| event.props["score"] }, "each score is its own event"
  end

  # --- who is recorded ---

  test "staff, simulated players and people who have not finished onboarding are not recorded: nothing is written at all" do
    ghost = User.create!(hca_uid: "sim!feedback", onboarded_at: Time.utc(2026, 11, 1))
    newcomer = users(:new_user)
    [ ghost, newcomer ].each do |person|
      result = feedback(user: person, score: "9", improve: "Words.")
      assert result.not_recorded?, person.hca_uid
      assert_not result.saved?
    end
    assert_equal 0, NpsResponse.count
    assert_equal 0, NpsState.where(user_id: [ ghost.id, newcomer.id ]).count
    assert_equal 0, AnalyticsEvent.where(name: "nps_answered").count
  end

  # --- what the pages read ---

  test "text_added_at is set when a later answer adds text, not when it repeats the same words, with a score or without" do
    answered_recently!
    feedback(score: "8", improve: "A.", now: NOW - 2.hours)
    assert_nil NpsResponse.sole.text_added_at, "written once"
    feedback(score: "8", improve: "A.", now: NOW - 1.hour)
    assert_nil NpsResponse.sole.text_added_at, "the same words again are kept once, so nothing was added"
    feedback(score: "8", doing_well: "B.", now: NOW)
    assert_equal NOW, NpsResponse.sole.text_added_at

    NpsState.for_user(@user).update!(last_answered_at: nil) # the first ask is due again, so a score is taken
    assert feedback(score: "8", doing_well: "B.", now: NOW + 1.minute).updated?
    assert_equal [ 8, NOW ], NpsResponse.pluck(:score, :text_added_at).sole, "a score with words already there adds no text"
  end

  test "full_columns names the boxes of today's entry this answer would take over the day's cap" do
    texts = { doing_well: "a" * 10, improve: "b" * 200 }
    assert_empty Nps::DayEntry.full_columns(@user, texts, now: NOW), "no entry today: nothing is full"
    NpsResponse.create!(user: @user, source: "link", answered_at: NOW - 1.hour, prompt_window_date: NOW.to_date, improve: "y" * 1900)
    assert_equal [ :improve ], Nps::DayEntry.full_columns(@user, texts, now: NOW)
    assert_empty Nps::DayEntry.full_columns(@user, texts, now: NOW + 1.day), "tomorrow is a new entry"
  end

  test "a score later the same day, with the same words, does not move when the words were written" do
    written_at = Time.utc(2026, 11, 12, 8)
    NpsResponse.create!(user: @user, source: "link", answered_at: written_at, prompt_window_date: written_at.to_date, improve: "Faster pages.") # an older entry with words and no score
    assert feedback(score: "9", improve: "Faster pages.", now: written_at + 15.hours).updated?
    assert_equal written_at + 15.hours, NpsResponse.sole.answered_at
    assert_equal written_at, NpsResponse.sole.text_written_at
  end

  test "text is cleaned like Orpheus's: control characters become spaces and markup stays text" do
    answered_recently!
    feedback(score: "8", improve: " <b>hi</b>\n\n & bye\u0000 ")
    assert_equal "<b>hi</b> & bye", NpsResponse.sole.improve
  end
end
