require "test_helper"

# Feedback from the /feedback page: text any time, a score only while a prompt is due, one entry per person per local day, and nothing
# recorded for people who are not measured.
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

  # --- text any time ---

  test "text alone is saved as the day's entry from the link, with no score, and the clock is left alone" do
    answered_recently!
    result = feedback(doing_well: "The bosses.", improve: "Faster pages.")
    assert result.created?
    row = NpsResponse.sole
    assert_equal [ nil, "link", "The bosses.", "Faster pages.", NOW, NOW.to_date, NOW.to_date ],
                 [ row.score, row.source, row.doing_well, row.improve, row.answered_at, row.answered_on, row.prompt_window_date ]
    assert_equal NOW - 1.day, state.last_answered_at
    assert_equal 0, AnalyticsEvent.where(name: "nps_answered").count, "feedback without a score is no nps_answered event"
  end

  test "a score sent when none is due is ignored and nothing is saved for it; the text still is" do
    answered_recently!
    assert feedback(score: "9", improve: "More shop items.").created?
    assert_equal [ [ nil, "More shop items." ] ], NpsResponse.pluck(:score, :improve)
    assert_equal NOW - 1.day, state.last_answered_at

    assert_equal [ Nps::Feedback::SCORE_GIVEN_MESSAGE ], feedback(score: "9").errors, "a score alone, not asked for, is nothing to save, and says why"
    assert_equal [ Nps::Feedback::EMPTY_MESSAGE ], feedback.errors, "nothing at all"
    assert_equal [ [ nil, "More shop items." ] ], NpsResponse.pluck(:score, :improve)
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
    assert Nps::Submit.call(user: @user, score: 3, source: "orpheus", window_date: @window, now: NOW + 1.minute).already?, "Orpheus cannot answer it again"
  end

  test "a score alone is enough while one is asked, and a bad one is refused with nothing saved" do
    [ "0", "11", "abc", "5.5" ].each do |score|
      assert_equal [ Nps::Submit::SCORE_MESSAGE ], feedback(score: score, improve: "Words.").errors, score
    end
    assert_equal 0, NpsResponse.count
    assert feedback(score: "10").created?
    assert_equal [ [ 10, nil, nil ] ], NpsResponse.pluck(:score, :doing_well, :improve)
  end

  test "nothing at all is refused, saying what is missing" do
    assert_equal [ Nps::Feedback::EMPTY_WITH_SCORE_MESSAGE ], feedback(doing_well: " ", improve: "\n").errors
    answered_recently!
    assert_equal [ Nps::Feedback::EMPTY_MESSAGE ], feedback.errors
    assert_equal 0, NpsResponse.count
  end

  test "feedback with no score leaves the prompt window open for Orpheus, even on the day the window opened" do
    feedback(improve: "Day one thoughts.", now: Time.utc(2026, 11, 11, 18)) # due already, no score given
    assert_equal [ Date.new(2026, 11, 11) ], NpsResponse.pluck(:prompt_window_date)
    assert Nps::Submit.call(user: @user, score: 9, source: "orpheus", window_date: @window, now: NOW).created?
    assert_equal [ [ Date.new(2026, 11, 11), nil ], [ NOW.to_date, 9 ] ], NpsResponse.order(:answered_on).pluck(:answered_on, :score)
  end

  # --- one entry per day ---

  test "a later send the same day is added to the day's entry: each box gets the new text at its end" do
    answered_recently!
    feedback(doing_well: "The bosses.", now: NOW - 3.hours)
    result = feedback(doing_well: "The music.", improve: "Faster pages.")
    assert result.updated?
    row = NpsResponse.sole
    assert_equal [ "The bosses. / The music.", "Faster pages." ], [ row.doing_well, row.improve ]
    assert_equal [ NOW - 3.hours, NOW, NOW, NOW ], [ row.answered_at, row.text_written_at, row.text_added_at, row.last_answer_at ],
                 "text added later moves the text times and the latest answer, not answered_at"
  end

  test "text added later the same day leaves the score's time alone, so the stats and the clock keep the day it was given" do
    @user.update_columns(time_zone: "Pacific Time (US & Canada)")
    scored_at = Time.utc(2026, 11, 12, 23, 30) # 15:30 on the 12th in California
    assert feedback(score: "9", now: scored_at).created?
    assert feedback(improve: "Faster pages.", now: scored_at + 1.hour).updated? # 00:30 UTC on the 13th, still the 12th there
    row = NpsResponse.sole
    assert_equal [ 9, scored_at, scored_at + 1.hour ], [ row.score, row.answered_at, row.last_answer_at ]
    assert_equal scored_at, state.last_answered_at
    assert_equal({ Date.new(2026, 11, 12) => 1 }, NpsResponse.scored.pluck(:answered_at).map { |time| time.utc.to_date }.tally,
                 "the score stays on the UTC day it was given")
    assert_equal scored_at, NpsResponse.scored.group(:user_id).maximum(:answered_at)[@user.id], "what Nps::BackfillStates reads"
  end

  test "a later answer that changes nothing (the same words, no score) writes nothing and asks Airtable for nothing" do
    answered_recently!
    feedback(improve: "Faster pages.", now: NOW - 1.hour)
    push = NpsAirtablePush.create!(nps_response: NpsResponse.sole, status: "sent", airtable_record_id: "recDay", sent_at: NOW - 1.hour)
    before = NpsResponse.sole.attributes
    assert feedback(improve: "Faster pages.").updated?
    assert_equal before, NpsResponse.sole.attributes
    assert_nil push.reload.update_requested_at
  end

  test "after Orpheus took a score today, feedback is added to that entry and keeps its score and source" do
    assert Nps::Submit.call(user: @user, score: 6, source: "strip", window_date: @window, now: NOW - 1.hour, improve: "More bosses.").created?
    assert feedback(score: "10", improve: "And a map.").updated?, "no score is asked any more, so the 10 is ignored"
    row = NpsResponse.sole
    assert_equal [ 6, "strip", @window, "More bosses. / And a map." ], [ row.score, row.source, row.prompt_window_date, row.improve ]
    assert_equal NOW - 1.hour, state.last_answered_at, "feedback alone does not restart the clock"
    assert_equal 1, AnalyticsEvent.where(name: "nps_answered").count
  end

  test "the same words sent twice in a row (a double click) are kept once" do
    answered_recently!
    2.times { feedback(improve: "More bosses.") }
    assert_equal "More bosses.", NpsResponse.sole.improve
    feedback(improve: "Bosses.")
    assert_equal "More bosses. / Bosses.", NpsResponse.sole.improve, "a different answer that ends the same way is still added"
  end

  test "each send is 300 characters a box at most, and a box is full at 2000 for the day: then a plain message and nothing saved" do
    answered_recently!
    assert_equal [ Nps::Submit::TEXT_MESSAGE ], feedback(improve: "x" * 301).errors
    6.times { |i| assert feedback(improve: i.to_s * 300, doing_well: "Fine #{i}.").saved? } # 6 x 300 + 5 joiners = 1815
    result = feedback(improve: "y" * 200, doing_well: "Seven.")
    assert_equal [ Nps::DayEntry::FULL_MESSAGE ], result.errors
    row = NpsResponse.sole
    assert_equal [ 1815, "Fine 5." ], [ row.improve.length, row.doing_well.split(" / ").last ]
    assert feedback(doing_well: "Still room here.").updated?, "the other box still takes text"
    assert feedback(improve: "z" * 182).updated?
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

  test "text_added_at is set when a later answer adds text, not when it only brings a score or repeats the same words" do
    answered_recently!
    feedback(improve: "A.", now: NOW - 2.hours)
    assert_nil NpsResponse.sole.text_added_at, "written once"
    feedback(improve: "A.", now: NOW - 1.hour)
    assert_nil NpsResponse.sole.text_added_at, "the same words again are kept once, so nothing was added"
    feedback(doing_well: "B.", now: NOW)
    assert_equal NOW, NpsResponse.sole.text_added_at

    NpsState.for_user(@user).update!(last_answered_at: nil) # the first ask is due again, so a score is taken
    assert feedback(score: "8", now: NOW + 1.minute).updated?
    assert_equal [ 8, NOW ], NpsResponse.pluck(:score, :text_added_at).sole, "a score alone adds no text"
  end

  test "full_columns names the boxes of today's entry this answer would take over the day's cap" do
    texts = { doing_well: "a" * 10, improve: "b" * 200 }
    assert_empty Nps::DayEntry.full_columns(@user, texts, now: NOW), "no entry today: nothing is full"
    NpsResponse.create!(user: @user, source: "link", answered_at: NOW - 1.hour, prompt_window_date: NOW.to_date, improve: "y" * 1900)
    assert_equal [ :improve ], Nps::DayEntry.full_columns(@user, texts, now: NOW)
    assert_empty Nps::DayEntry.full_columns(@user, texts, now: NOW + 1.day), "tomorrow is a new entry"
  end

  test "wrote_recently? is true for words in either box in the last 3 days, and not for a score alone or older words" do
    assert_not Nps::Feedback.wrote_recently?(@user, now: NOW)
    NpsResponse.create!(user: @user, source: "orpheus", score: 9, answered_at: NOW - 1.day, prompt_window_date: (NOW - 1.day).to_date)
    assert_not Nps::Feedback.wrote_recently?(@user, now: NOW), "a score with no words"
    NpsResponse.create!(user: @user, source: "link", answered_at: NOW - 4.days, prompt_window_date: (NOW - 4.days).to_date, doing_well: "Old.")
    assert_not Nps::Feedback.wrote_recently?(@user, now: NOW), "words older than the interval"
    NpsResponse.where(answered_on: (NOW - 1.day).to_date).update_all(improve: "New.", text_written_at: NOW - 1.day)
    assert Nps::Feedback.wrote_recently?(@user, now: NOW)
    assert_not Nps::Feedback.wrote_recently?(users(:new_user), now: NOW), "only the person's own entries"
  end

  test "wrote_recently? counts from when the words were written: a score later the same day does not stretch it" do
    written_at = Time.utc(2026, 11, 12, 8)
    feedback(improve: "Faster pages.", now: written_at) # a score is due, but none given
    assert feedback(score: "9", now: written_at + 15.hours).updated?
    assert_equal written_at + 15.hours, NpsResponse.sole.answered_at
    assert Nps::Feedback.wrote_recently?(@user, now: written_at + 3.days - 1.minute)
    assert_not Nps::Feedback.wrote_recently?(@user, now: written_at + 3.days + 14.hours), "3 days after the words, though under 3 after the score"
  end

  test "text is cleaned like Orpheus's: control characters become spaces and markup stays text" do
    answered_recently!
    feedback(improve: " <b>hi</b>\n\n & bye\u0000 ")
    assert_equal "<b>hi</b> & bye", NpsResponse.sole.improve
  end
end
