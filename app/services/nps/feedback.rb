module Nps
  # Records feedback from the /feedback page, which a player can open any time. The two text boxes are always there; the 1 to 10 question is
  # asked only while a prompt is due for them (Nps::Cadence), so the score is taken only then. A score sent when none is due (a page left
  # open past an answer in another tab, a made-up field) is ignored and nothing is saved for it; the text still is.
  #
  #   Nps::Feedback.call(user:, score: "9", doing_well: "...", improve: "...")
  #   # -> Result(status: :created | :updated | :invalid | :not_recorded, response:, errors: [...])
  #
  # Text in at least one of the two boxes is always needed; the score is optional, but never goes alone (Amber, 2026-12-14). Written by Nps::DayEntry, so it lands in the person's entry for their local day (new, or
  # merged into the one they have, say from Orpheus); a score here answers the due prompt like Orpheus would and restarts the clock, text
  # alone does not. Sending again later is fine: the text is added to the day's boxes. The person's nps_states row is locked for the
  # transaction, so a double click queues up behind the first and its text is kept once.
  #
  # A score with no text is refused: with EMPTY_WITH_SCORE_MESSAGE while the question is asked, or SCORE_GIVEN_MESSAGE when none is asked any
  # more (it was given in another tab meanwhile), so the person knows why the question is gone.
  #
  # Staff, simulated players and listed testers (not Nps::Eligibility.participant?) may see the page, but what they send is `:not_recorded`:
  # nothing is written, not even a cadence row.
  module Feedback
    Result = DayEntry::Result

    SOURCE = "link".freeze
    EMPTY_MESSAGE = "Write something in one of the boxes first.".freeze
    EMPTY_WITH_SCORE_MESSAGE = Submit::FEEDBACK_MESSAGE
    SCORE_GIVEN_MESSAGE = "You've already given a score for now. Write something in one of the boxes to send feedback.".freeze

    module_function

    def call(user:, score: nil, doing_well: nil, improve: nil, now: Time.current, config: Config.current)
      return Result.new(status: :not_recorded, response: nil, errors: []) unless Eligibility.participant?(user)

      texts = Submit.clean_texts(doing_well, improve)
      return invalid(Submit::TEXT_MESSAGE) if Submit.too_long?(texts)

      NpsState.transaction do
        state = NpsState.for_user(user).lock!
        window = asked_window(user, state, now: now, config: config)
        value = window && score.present? ? Submit.parse_score(score) : nil
        next invalid(Submit::SCORE_MESSAGE) if window && score.present? && value.nil?
        next invalid(empty_message(window, score)) unless Submit.feedback?(texts)

        DayEntry.write(user: user, state: state, score: value, texts: texts, source: SOURCE, window_date: window, now: now)
      end
    end

    # The prompt window the page asks the score for right now, or nil when no score is asked (not due, or that window already has a score).
    # The page reads this too, to decide whether to show the question.
    def asked_window(user, state, now: Time.current, config: Config.current)
      verdict = Cadence.verdict(user, state: state, now: now, config: config)
      verdict.window_date if verdict.due? && !NpsResponse.scored.exists?(user_id: user.id, prompt_window_date: verdict.window_date)
    end

    # No text: what to tell the person. A score with no window means the question went away since the page was loaded.
    def empty_message(window, score)
      if score.blank? then EMPTY_MESSAGE
      elsif window then EMPTY_WITH_SCORE_MESSAGE
      else SCORE_GIVEN_MESSAGE
      end
    end
    private_class_method :empty_message

    def invalid(message) = Result.new(status: :invalid, response: nil, errors: [ message ])
    private_class_method :invalid
  end
end
