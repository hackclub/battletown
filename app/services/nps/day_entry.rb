module Nps
  # Writes one answer into the person's entry for their local day: the one shared path of Nps::Submit (Orpheus) and Nps::Feedback (the
  # /feedback page). Called inside the caller's transaction, with the person's nps_states row already locked, so two answers from the same
  # person queue up and the day's entry is read and written by one of them at a time. The unique [user, answered_on] index has the last word.
  #
  #   Nps::DayEntry.write(user:, state:, score: 9, texts: { doing_well: "...", improve: nil }, source: "orpheus", window_date: date, now:)
  #   # -> Result(status: :created | :updated | :invalid, response:, errors: [...])
  #
  # No entry today: a new one. An entry today: merged into it.
  # - Text is added to the end of its box, after NpsResponse::TEXT_JOINER (the same words twice in a row, a double click, are kept once). A
  #   box that would go over NpsResponse::STORED_TEXT_MAX is refused with FULL_MESSAGE, and nothing of this answer is saved.
  # - A score replaces the one there (the newest wins), takes `source`, records `window_date` as the prompt it answered, and moves
  #   `answered_at` to `now`: `answered_at` is the score's time, so text added later never moves a score to another day in the stats.
  # - Text that was added sets `text_written_at` and `text_added_at` (so /admin/nps can say a box was
  #   written to later) to `now`.
  # An answer that changes nothing (the same words again, no score) writes nothing.
  #
  # Only a score restarts the 3-day clock and resets the dismissal count (feedback alone does not), and only a score is an `nps_answered`
  # event. A change to an entry whose Airtable row exists (or is on its way) asks for that row to be updated (Nps::AirtablePush). An entry
  # with no score is never sent to Airtable; the answer that gives it its first score queues it.
  #
  # `visit` is the analytics visit of the web request that carries the answer (nil when there is none: a job, a person who opted out).
  # A new entry stores it; an entry that exists keeps the one it has and only takes this one when it has none (the first answer's visit stays).
  #
  # A score also stores, on the entry, counted coding seconds, ships submitted and days since onboarding (Asks.snapshot), flag on or off. `ask` is
  # the open NpsAsk the score answers (staged timing only; nil otherwise): its stage is stored on the entry and the ask is closed as answered.
  #
  # The caller has already checked the score (1 to 10 or nil), cleaned the text (NpsResponse.clean_text) and kept each answer to TEXT_MAX.
  module DayEntry
    Result = Data.define(:status, :response, :errors) do
      def created? = status == :created
      def updated? = status == :updated
      def saved? = created? || updated?
      def already? = status == :already
      def invalid? = status == :invalid
      def not_recorded? = status == :not_recorded
    end

    FULL_MESSAGE = "That box is full for today. Clear it to send the rest.".freeze
    INCOMPLETE_MESSAGE = "A score and some words are both needed.".freeze

    module_function

    def write(user:, state:, score:, texts:, source:, window_date:, now:, visit: nil, ask: nil)
      day = Hours::Days.local_date(now, user)
      response = NpsResponse.find_by(user_id: user.id, answered_on: day)
      return invalid(INCOMPLETE_MESSAGE) unless complete?(response, score, texts)

      extra = score ? answer_facts(user, ask, now) : {}
      result = response ? merge(response, score, texts, source, window_date, now, visit, extra) : create(user, day, score, texts, source, window_date, now, visit, extra)
      return result unless result.saved?

      if score
        state.update!(last_answered_at: now, dismissals_in_a_row: 0)
        Asks.close!(ask, "answered", now: now)
        Analytics::Product.nps_answered(result.response)
      end
      result
    end

    # The one rule behind every channel: an entry is never left without a score or without words (Amber, 2026-12-14). A new entry needs both from
    # this answer; an entry that exists keeps what it has, so an answer may add words to a scored entry, or a score to an entry with words.
    # What is stored with a score, flag on or off: the stage that asked (only when an ask was open), counted coding seconds, ships submitted and days
    # since onboarding. Stored in Battletown's own table only; Nps::AirtableRow never sends them.
    def answer_facts(user, ask, now)
      # An answer is never lost to the totals query: if the snapshot fails it is reported and the answer is saved without those numbers.
      # A score with no open ask leaves an earlier stage on the day's entry alone (compact drops the nil): intended, a real ask's stage is not erased.
      snapshot = begin
        Asks.snapshot(user, now: now)
      rescue StandardError => error
        Rails.error.report(error, handled: true, severity: :error, context: { step: "nps.day_entry.snapshot" })
        {}
      end
      snapshot.merge(stage: ask&.stage).compact
    end
    private_class_method :answer_facts

    def complete?(response, score, texts)
      scored = !score.nil? || !response&.score.nil?
      worded = texts.values.any? || response&.free_text?
      scored && worded
    end
    private_class_method :complete?

    # The boxes of the person's entry for today that this answer would take over NpsResponse::STORED_TEXT_MAX (none without an entry yet), so
    # the /feedback page can put FULL_MESSAGE next to the right box. A read only; `write` decides.
    def full_columns(user, texts, now:)
      response = NpsResponse.find_by(user_id: user.id, answered_on: Hours::Days.local_date(now, user))
      return [] unless response

      NpsResponse::TEXT_COLUMNS.select { |column| join(response[column], texts[column]).to_s.length > NpsResponse::STORED_TEXT_MAX }
    end

    # One box with one answer added to its end (the same words again, a double click, are kept once).
    def join(before, added)
      if added.nil? || before == added || before.to_s.end_with?("#{NpsResponse::TEXT_JOINER}#{added}") then before
      elsif before.nil? then added
      else "#{before}#{NpsResponse::TEXT_JOINER}#{added}"
      end
    end
    private_class_method :join

    # Each box with the new answer added to the end, or nil when one would go over the cap.
    def joined_texts(response, texts)
      NpsResponse::TEXT_COLUMNS.to_h do |column|
        joined = join(response[column], texts[column])
        return nil if joined.to_s.length > NpsResponse::STORED_TEXT_MAX

        [ column, joined ]
      end
    end
    private_class_method :joined_texts

    def merge(response, score, texts, source, window_date, now, visit, extra)
      joined = joined_texts(response, texts)
      return invalid(FULL_MESSAGE) unless joined

      changes = joined
      changes.merge!(text_written_at: now, text_added_at: now) if joined.any? { |column, text| text != response[column] }
      changes.merge!(score: score, source: source, prompt_window_date: window_date, answered_at: now, **extra) if score
      response.update!(changes)
      keep_first_visit(response, visit)
      # An entry that had no score (feedback only, never pushed) has one now: it goes to Airtable as a new row, with the day's text too.
      AirtablePush.enqueue(response) if response.saved_change_to_score? && response.score_before_last_save.nil?
      AirtablePush.entry_changed(response, now: now) if response.saved_changes?
      Result.new(status: :updated, response: response, errors: [])
    end
    private_class_method :merge

    # The visit of the entry's first web answer stays; a later answer only fills it in when it is empty. A column write of its own, so it is
    # not a change to the entry that Airtable needs to hear about.
    def keep_first_visit(response, visit)
      response.update_columns(analytics_visit_id: visit.id) if visit && response.analytics_visit_id.nil?
    end
    private_class_method :keep_first_visit

    # A savepoint, so a lost race on the unique day index does not poison the caller's transaction: the winner's entry is merged into.
    def create(user, day, score, texts, source, window_date, now, visit, extra)
      response = NpsResponse.transaction(requires_new: true) do
        NpsResponse.create!(user: user, score: score, doing_well: texts[:doing_well], improve: texts[:improve], source: source, answered_at: now,
                            answered_on: day, prompt_window_date: score ? window_date : day, text_written_at: (now if texts.values.any?), analytics_visit_id: visit&.id, **extra)
      end
      Result.new(status: :created, response: response, errors: [])
    rescue ActiveRecord::RecordNotUnique
      merge(NpsResponse.find_by!(user_id: user.id, answered_on: day), score, texts, source, window_date, now, visit, extra)
    rescue ActiveRecord::RecordInvalid => error
      raise unless error.record.errors.of_kind?(:answered_on, :taken)

      merge(NpsResponse.find_by!(user_id: user.id, answered_on: day), score, texts, source, window_date, now, visit, extra)
    end
    private_class_method :create

    def invalid(message) = Result.new(status: :invalid, response: nil, errors: [ message ])
    private_class_method :invalid
  end
end
