module Nps
  # Records feedback from the /feedback page, which a player can open any time. Both parts are required (Amber, 2026-12-14): the 1 to 10
  # score AND text in at least one of the two boxes. Nothing is saved without both, so there is never an entry with no score (Unified's NPS
  # formulas would read a blank score as a detractor) and never a score without words.
  #
  #   Nps::Feedback.call(user:, score: "9", doing_well: "...", improve: "...")
  #   # -> Result(status: :created | :updated | :invalid | :not_recorded, response:, errors: [...])
  #
  # Written by Nps::DayEntry, so it lands in the person's entry for their local day (new, or merged into the one they have, say from Orpheus):
  # the newest score wins, text is added to the day's boxes, and the score restarts the 3-day clock. When a prompt is due the score answers
  # it, like Orpheus would; when none is due it is simply the day's newest score (its window is the local date). Sending again later is fine.
  # With staged timing (flag `nps_stages`) a score here, with an ask open (even one still waiting for the gap), answers that ask and closes it.
  # The person's nps_states row is locked for the transaction, so a double click queues up behind the first and its text is kept once.
  #
  # Staff, simulated players and listed testers (not Nps::Eligibility.participant?) may see the page, but what they send is `:not_recorded`:
  # nothing is written, not even a cadence row.
  module Feedback
    Result = DayEntry::Result

    SOURCE = "link".freeze
    SCORE_MESSAGE = Submit::SCORE_MESSAGE
    TEXT_REQUIRED_MESSAGE = Submit::FEEDBACK_MESSAGE

    module_function

    def call(user:, score: nil, doing_well: nil, improve: nil, visit: nil, now: Time.current, config: Config.current)
      return Result.new(status: :not_recorded, response: nil, errors: []) unless Eligibility.participant?(user)

      texts = Submit.clean_texts(doing_well, improve)
      return invalid(Submit::TEXT_MESSAGE) if Submit.too_long?(texts)

      value = Submit.parse_score(score)
      return invalid(SCORE_MESSAGE) unless value
      return invalid(TEXT_REQUIRED_MESSAGE) unless Submit.feedback?(texts)

      NpsState.transaction do
        state = NpsState.for_user(user).lock!
        # Staged timing: the score answers the person's oldest open ask (waiting or due), which closes it, and its window is the local date, never
        # the ask's own (that one only ever belongs to a score given to Orpheus, so two asks never share a window).
        staged = Asks.staged?(user)
        ask = Asks.oldest_open(user, now: now) if staged
        window = (asked_window(user, state, now: now, config: config) unless staged) || Hours::Days.local_date(now, user)
        DayEntry.write(user: user, state: state, score: value, texts: texts, source: SOURCE, window_date: window, now: now, visit: visit, ask: ask)
      end
    end

    # The prompt window a score here would answer right now, or nil when none is due (not due, or that window already has a score).
    def asked_window(user, state, now: Time.current, config: Config.current)
      verdict = Cadence.verdict(user, state: state, now: now, config: config)
      verdict.window_date if verdict.due? && !NpsResponse.scored.exists?(user_id: user.id, prompt_window_date: verdict.window_date)
    end

    def invalid(message) = Result.new(status: :invalid, response: nil, errors: [ message ])
    private_class_method :invalid
  end
end
