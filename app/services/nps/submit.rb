module Nps
  # Records one answer to the survey, from the in-app prompt (Orpheus, and the same bubble on a phone).
  #
  #   Nps::Submit.call(user:, score: "9", doing_well: "...", improve: "...", source: "orpheus", window_date: date)
  #   # -> Result(status: :created | :updated | :already | :invalid, response:, errors: [...])
  #
  # Idempotent and race-safe: the person's nps_states row is locked for the transaction (a double click or two tabs queue up), and a prompt
  # window that already has a score can never be answered again. A second answer is `:already`, not an error. The answer is written by
  # Nps::DayEntry: into a new entry for the person's local day (`:created`), or merged into the one they already have today, say written on
  # the /feedback page (`:updated`). The score restarts the 3-day clock and resets the dismissal count.
  #
  # `window_date` is the prompt the person answers: it must be the CURRENT due window (a stale form of an answered or dismissed prompt
  # is `:already`). The score is 1 to 10 and required here (NpsResponse::ASKED_SCORES); older rows may hold a 0 from the first version of the
  # survey.
  module Submit
    Result = DayEntry::Result

    SOURCES = %w[orpheus strip].freeze # the prompt's channels (the /feedback page is Nps::Feedback)
    SCORE_MESSAGE = "Pick a number from 1 to 10.".freeze
    TEXT_MESSAGE = "Keep each answer to #{NpsResponse::TEXT_MAX} characters or fewer.".freeze

    module_function

    def call(user:, score:, source:, window_date:, doing_well: nil, improve: nil, now: Time.current, config: Config.current)
      value = parse_score(score)
      texts = clean_texts(doing_well, improve)
      problems = []
      problems << SCORE_MESSAGE unless value
      problems << TEXT_MESSAGE if too_long?(texts)
      problems << "That didn't work." unless SOURCES.include?(source) && window_date.is_a?(Date)
      return Result.new(status: :invalid, response: nil, errors: problems) if problems.any?

      NpsState.transaction do
        state = NpsState.for_user(user).lock!
        next already unless open?(user, state, window_date, now, config)

        DayEntry.write(user: user, state: state, score: value, texts: texts, source: source, window_date: window_date, now: now)
      end
    end

    # A whole number from 1 to 10, as an Integer or its plain digits; nil for anything else.
    def parse_score(score)
      return score if score.is_a?(Integer) && NpsResponse::ASKED_SCORES.cover?(score)

      Integer(score, 10) if score.is_a?(String) && score.match?(/\A(?:10|[1-9])\z/)
    end

    def clean_texts(doing_well, improve) = { doing_well: NpsResponse.clean_text(doing_well), improve: NpsResponse.clean_text(improve) }

    def too_long?(texts) = texts.values.any? { |text| text.to_s.length > NpsResponse::TEXT_MAX }

    # Due now, for this very window, and no score has answered it yet (an entry with feedback only, from the page, leaves it open).
    def open?(user, state, window_date, now, config)
      verdict = Cadence.verdict(user, state: state, now: now, config: config)
      verdict.due? && verdict.window_date == window_date && !NpsResponse.scored.exists?(user_id: user.id, prompt_window_date: window_date)
    end

    def already = Result.new(status: :already, response: nil, errors: [])
    private_class_method :already
  end
end
