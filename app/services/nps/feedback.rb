module Nps
  # Records feedback from the /feedback page, which a player can open any time. The two text boxes are always there; the 1 to 10 question is
  # asked only while a prompt is due for them (Nps::Cadence), so the score is taken only then. A score sent when none is due (a page left
  # open past an answer in another tab, a made-up field) is ignored and nothing is saved for it; the text still is.
  #
  #   Nps::Feedback.call(user:, score: "9", doing_well: "...", improve: "...")
  #   # -> Result(status: :created | :updated | :invalid | :not_recorded, response:, errors: [...])
  #
  # At least one of a score and some text is needed. Written by Nps::DayEntry, so it lands in the person's entry for their local day (new, or
  # merged into the one they have, say from Orpheus); a score here answers the due prompt like Orpheus would and restarts the clock, text
  # alone does not. Sending again later is fine: the text is added to the day's boxes. The person's nps_states row is locked for the
  # transaction, so a double click queues up behind the first and its text is kept once.
  #
  # A score alone, sent when none is asked any more (it was given in another tab meanwhile), is refused with SCORE_GIVEN_MESSAGE, so the
  # person knows why the question is gone; with text, the text is saved as usual.
  #
  # Staff, simulated players and listed testers (not Nps::Eligibility.participant?) may see the page, but what they send is `:not_recorded`:
  # nothing is written, not even a cadence row.
  module Feedback
    Result = DayEntry::Result

    SOURCE = "link".freeze
    EMPTY_MESSAGE = "Write something in one of the boxes first.".freeze
    EMPTY_WITH_SCORE_MESSAGE = "Pick a number or write something first.".freeze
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
        next invalid(empty_message(window, score)) if value.nil? && texts.values.all?(&:nil?)

        DayEntry.write(user: user, state: state, score: value, texts: texts, source: SOURCE, window_date: window, now: now)
      end
    end

    # The prompt window the page asks the score for right now, or nil when no score is asked (not due, or that window already has a score).
    # The page reads this too, to decide whether to show the question.
    def asked_window(user, state, now: Time.current, config: Config.current)
      verdict = Cadence.verdict(user, state: state, now: now, config: config)
      verdict.window_date if verdict.due? && !NpsResponse.scored.exists?(user_id: user.id, prompt_window_date: verdict.window_date)
    end

    # True when the person wrote in either box in the last nps.interval_days (3 days), counted from when the words were written
    # (`text_written_at`, which a later score does not move): then Orpheus, after the score, does not ask the two questions again, and only
    # offers a link to this page (NpsHelper).
    def wrote_recently?(user, now: Time.current, config: Config.current)
      NpsResponse.where(user_id: user.id, text_written_at: (now - config.interval)..).where("doing_well IS NOT NULL OR improve IS NOT NULL").exists?
    end

    # Nothing to save: what to tell the person. A score with no window means the question went away since the page was loaded.
    def empty_message(window, score)
      if window then EMPTY_WITH_SCORE_MESSAGE
      elsif score.present? then SCORE_GIVEN_MESSAGE
      else EMPTY_MESSAGE
      end
    end
    private_class_method :empty_message

    def invalid(message) = Result.new(status: :invalid, response: nil, errors: [ message ])
    private_class_method :invalid
  end
end
