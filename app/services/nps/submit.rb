module Nps
  # Records one answer to the survey, for every channel (Orpheus, its phone strip, the Slack link), so they all follow the same rules.
  #
  #   Nps::Submit.call(user:, score: "9", doing_well: "...", improve: "...", source: "orpheus", window_date: date)
  #   # -> Result(status: :created | :already | :invalid, response:, errors: [...])
  #
  # Idempotent and race-safe: the person's nps_states row is locked for the transaction (a double click or two tabs queue up), and the
  # unique [user, prompt window] index on nps_responses has the last word, so one prompt can never be answered twice. A second answer
  # is `:already`, not an error. An answer restarts the 3-day clock and resets both "in a row" counters.
  #
  # `window_date` is the prompt the person answers. For the in-app channels it must be the CURRENT due window (a stale form of an
  # answered or dismissed prompt is `:already`). A Slack link may answer an older window once; it counts as an answer from a real
  # person and restarts the clock, unless the person already answered by any channel since that prompt opened.
  module Submit
    Result = Data.define(:status, :response, :errors) do
      def created? = status == :created
      def already? = status == :already
      def invalid? = status == :invalid
    end

    SCORE_MESSAGE = "Pick a number from 0 to 10.".freeze
    TEXT_MESSAGE = "Keep each answer to #{NpsResponse::TEXT_MAX} characters or fewer.".freeze

    module_function

    def call(user:, score:, source:, window_date:, doing_well: nil, improve: nil, now: Time.current, config: Config.current)
      value = parse_score(score)
      texts = { doing_well: NpsResponse.clean_text(doing_well), improve: NpsResponse.clean_text(improve) }
      problems = []
      problems << SCORE_MESSAGE unless value
      problems << TEXT_MESSAGE if texts.values.any? { |text| text.to_s.length > NpsResponse::TEXT_MAX }
      problems << "That didn't work." unless NpsResponse::SOURCES.include?(source) && window_date.is_a?(Date)
      return Result.new(status: :invalid, response: nil, errors: problems) if problems.any?

      NpsState.transaction do
        state = NpsState.for_user(user).lock!
        next already unless open?(user, state, source, window_date, now, config)

        save(user, state, value, texts, source, window_date, now)
      end
    end

    # True when the person already answered this prompt by any channel (the Slack page says "you already answered").
    def answered?(user, window_date, state: nil) = Window.answered?(user, window_date, state: state)

    def parse_score(score)
      return score if score.is_a?(Integer) && NpsResponse::SCORES.cover?(score)

      Integer(score, 10) if score.is_a?(String) && score.match?(/\A(?:10|[0-9])\z/)
    end
    private_class_method :parse_score

    def open?(user, state, source, window_date, now, config)
      return !Window.answered?(user, window_date, state: state) if source == "slack_dm"

      verdict = Cadence.verdict(user, state: state, now: now, config: config)
      verdict.due? && verdict.window_date == window_date && !NpsResponse.exists?(user_id: user.id, prompt_window_date: window_date)
    end
    private_class_method :open?

    def save(user, state, score, texts, source, window_date, now)
      response = NpsResponse.transaction(requires_new: true) do # a savepoint: a lost race must not poison this transaction
        NpsResponse.create!(user: user, score: score, doing_well: texts[:doing_well], improve: texts[:improve], source: source,
                            answered_at: now, prompt_window_date: window_date)
      end
      state.update!(last_answered_at: now, dismissals_in_a_row: 0, dms_unanswered_in_a_row: 0)
      Analytics::Product.nps_answered(response)
      Result.new(status: :created, response: response, errors: [])
    rescue ActiveRecord::RecordNotUnique
      already
    rescue ActiveRecord::RecordInvalid => error
      raise unless error.record.errors.of_kind?(:prompt_window_date, :taken)

      already
    end
    private_class_method :save

    def already = Result.new(status: :already, response: nil, errors: [])
    private_class_method :already
  end
end
