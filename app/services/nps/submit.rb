module Nps
  # Records one answer to the survey, from the in-app prompt (Orpheus, and the same bubble on a phone).
  #
  #   Nps::Submit.call(user:, score: "9", doing_well: "...", improve: "...", source: "orpheus", window_date: date)
  #   # -> Result(status: :created | :updated | :already | :invalid, response:, errors: [...])
  #
  # Idempotent and race-safe: the person's nps_states row is locked for the transaction (a double click or two tabs queue up), and a prompt
  # window that already has a score can never be answered again. A second answer is `:already`, not an error, and its score is dropped, but
  # its text is kept in the day's entry like feedback from the /feedback page (the person had to write it; a double click's same words are
  # kept once). The answer is written by
  # Nps::DayEntry: into a new entry for the person's local day (`:created`), or merged into the one they already have today, say written on
  # the /feedback page (`:updated`). The score restarts the 3-day clock and resets the dismissal count.
  #
  # `window_date` is the prompt the person answers: it must be the CURRENT due window (a stale form of an answered or dismissed prompt
  # is `:already`). The score is 1 to 10 and required here (NpsResponse::ASKED_SCORES); older rows may hold a 0 from the first version of the
  # survey. A score never goes alone: at least one of the two boxes must have text (Amber, 2026-12-14: "people cannot submit nps without
  # giving feedback"). Older score-only rows stay as they are.
  module Submit
    Result = DayEntry::Result

    SOURCES = %w[orpheus strip].freeze # the prompt's channels (the /feedback page is Nps::Feedback)
    SCORE_MESSAGE = "Pick a number from 1 to 10.".freeze
    TEXT_MESSAGE = "Keep each answer to #{NpsResponse::TEXT_MAX} characters or fewer.".freeze
    FEEDBACK_MESSAGE = "Write something in at least one of the boxes to send your score.".freeze

    module_function

    def call(user:, score:, source:, window_date:, doing_well: nil, improve: nil, visit: nil, now: Time.current, config: Config.current)
      value = parse_score(score)
      texts = clean_texts(doing_well, improve)
      problems = []
      problems << SCORE_MESSAGE unless value
      problems << FEEDBACK_MESSAGE unless feedback?(texts)
      problems << TEXT_MESSAGE if too_long?(texts)
      problems << "That didn't work." unless SOURCES.include?(source) && window_date.is_a?(Date)
      return Result.new(status: :invalid, response: nil, errors: problems) if problems.any?

      NpsState.transaction do
        state = NpsState.for_user(user).lock!
        ask = Asks.oldest_open(user, now: now) if Asks.staged?(user)
        next text_only(user, state, texts, source, now, visit) unless open?(user, state, window_date, now, config, ask)

        DayEntry.write(user: user, state: state, score: value, texts: texts, source: source, window_date: window_date, now: now, visit: visit, ask: ask)
      end
    end

    # A whole number from 1 to 10, as an Integer or its plain digits; nil for anything else.
    def parse_score(score)
      return score if score.is_a?(Integer) && NpsResponse::ASKED_SCORES.cover?(score)

      Integer(score, 10) if score.is_a?(String) && score.match?(/\A(?:10|[1-9])\z/)
    end

    def clean_texts(doing_well, improve) = { doing_well: NpsResponse.clean_text(doing_well), improve: NpsResponse.clean_text(improve) }

    # True when at least one box has text left after cleaning (spaces alone do not count).
    def feedback?(texts) = texts.values.any?

    def too_long?(texts) = texts.values.any? { |text| text.to_s.length > NpsResponse::TEXT_MAX }

    # Due now, for this very window, and no score has answered it yet (an entry with feedback only, from the page, leaves it open).
    # `ask` is the person's oldest open ask when staged timing is on (the flag is read by the caller, which loaded it under the lock), nil for the clock.
    def open?(user, state, window_date, now, config, ask = nil)
      verdict = Cadence.verdict(user, state: state, now: now, config: config, staged: Asks.staged?(user), ask: ask)
      verdict.due? && verdict.window_date == window_date && !NpsResponse.scored.exists?(user_id: user.id, prompt_window_date: window_date)
    end

    def already = Result.new(status: :already, response: nil, errors: [])
    private_class_method :already

    # The prompt is no longer open (answered in another tab, or not due): its score is dropped, and its words go into today's entry only when that
    # entry already has a score (so the clock and the stats are left alone). With no scored entry today nothing is written. Still `:already`; a
    # box that is full for today refuses it as usual.
    def text_only(user, state, texts, source, now, visit)
      today = NpsResponse.find_by(user_id: user.id, answered_on: Hours::Days.local_date(now, user))
      return already unless today&.scored? # no scored entry today to add words to: nothing is written, never a bare entry of words

      written = DayEntry.write(user: user, state: state, score: nil, texts: texts, source: source, window_date: nil, now: now, visit: visit)
      written.invalid? ? written : Result.new(status: :already, response: written.response, errors: [])
    end
    private_class_method :text_only
  end
end
