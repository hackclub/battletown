module Ships
  # The review page's unsent work on a ship (ships.review_draft), and the one way anything writes it: the page's autosave (Admin::ShipsController#draft)
  # and a pre-review by Claude through the admin MCP server (prereview_ship). Never a decision: a reviewer still presses Send on the page.
  #
  # The draft holds what the page puts back when it opens:
  #   answers             { check key => "yes" | "no" } a reviewer gave (Ships::Checklist keys)
  #   outcome, note       the outcome they picked and the message (a Changes needed note is one to-do a line)
  #   technical_features, overrides, inputs
  # and, kept apart so they are never taken for a reviewer's own work, a pre-review's suggestions:
  #   suggested           { check key => "yes" | "no" }; reasons: { check key => one line }; suggested_by ("claude"), suggested_at
  # The page shows a suggestion as answered, tagged "(Claude: reason)", until a reviewer answers or changes that check. Its autosave never sends the
  # suggestion keys: `save` keeps them, minus the checks the reviewer has now answered or dismissed.
  module ReviewDraft
    KEYS = %w[answers outcome note technical_features overrides inputs].freeze
    SUGGESTION_KEYS = %w[suggested reasons suggested_by suggested_at].freeze
    MAX_BYTES = 10_000
    ANSWERS = %w[yes no].freeze
    REASON_MAX = 200
    SUGGESTED_BY = "claude".freeze

    Conflict = Data.define(:by, :at)
    Saved = Data.define(:at)
    # What a pre-review did: the checks it suggested (or left as they were), the ones a reviewer had answered (never replaced), keys that are not a
    # check on this ship, and whether the to-do text and technical features went in ("saved", "unchanged", "kept_reviewers", or nil when not sent).
    Suggestion = Data.define(:suggested, :unchanged, :answered_by_reviewer, :unknown, :note, :technical_features, :changed, :draft)

    class TooLarge < StandardError; end
    class Invalid < StandardError; end

    module_function

    # The page's autosave. `body` is the page's draft (KEYS only), `base` the draft time the page last saw. A save over another reviewer's newer draft
    # is a Conflict unless `force`. `dismissed` are suggested checks the reviewer took back (Change) without answering.
    def save(ship, body, by:, base: nil, force: false, dismissed: [])
      body = body.to_h.stringify_keys.slice(*KEYS)
      raise TooLarge if body.to_json.bytesize > MAX_BYTES

      ship.with_lock do
        known = base.to_s.presence && Time.zone.parse(base.to_s)
        other = ship.review_draft_updated_by_id.present? && ship.review_draft_updated_by_id != by.id
        if other && ship.review_draft_updated_at && (known.nil? || ship.review_draft_updated_at > known) && !force
          return Conflict.new(by: ship.review_draft_updated_by&.display_name.presence || "Another reviewer", at: ship.review_draft_updated_at)
        end

        now = Time.current
        ship.update_columns(review_draft: body.merge(kept_suggestions(ship.review_draft, answered: (body["answers"] || {}).keys, dismissed: dismissed)),
                            review_draft_updated_at: now, review_draft_updated_by_id: by.id)
        Saved.new(at: now)
      end
    end

    # The suggestions of `draft` that still stand: none for a check a reviewer has answered or dismissed.
    def kept_suggestions(draft, answered:, dismissed:)
      suggested = (draft || {}).fetch("suggested", {})
      return {} unless suggested.is_a?(Hash) && suggested.any?

      gone = (Array(answered) + Array(dismissed)).map(&:to_s)
      kept = suggested.except(*gone)
      return {} if kept.empty?

      { "suggested" => kept, "reasons" => (draft["reasons"] || {}).slice(*kept.keys), "suggested_by" => draft["suggested_by"], "suggested_at" => draft["suggested_at"] }
    end

    # A pre-review: Claude's answers for the checks (`answers`: { key => { "answer" => "yes"|"no", "reason" => one line } }), the to-do list for a
    # Changes needed (one string a to-do) and the technical features, written into the draft without deciding anything. A check a reviewer already
    # answered, and a to-do note or technical features a reviewer already wrote, are never replaced (they come back in the result). The same call twice
    # changes nothing the second time. `keys` are the checks this ship has (Ships::Checklist).
    def suggest!(ship, answers:, keys:, by:, todos: nil, technical_features: nil)
      raise Invalid, "Only a ship waiting for review takes a pre-review." unless ship.status_submitted?

      ship.with_lock do
        raise Invalid, "Only a ship waiting for review takes a pre-review." unless ship.status_submitted?

        draft = (ship.review_draft || {}).deep_dup
        human = draft.fetch("answers", {}).to_h
        suggested = draft.fetch("suggested", {}).to_h
        reasons = draft.fetch("reasons", {}).to_h
        result = { suggested: [], unchanged: [], answered_by_reviewer: [], unknown: [] }

        answers.to_h.each do |key, given|
          key = key.to_s
          answer, reason = parse(key, given)
          next result[:unknown] << key unless keys.include?(key)
          next result[:answered_by_reviewer] << key if human.key?(key)
          next result[:unchanged] << key if suggested[key] == answer && reasons[key].to_s == reason

          suggested[key] = answer
          reason.empty? ? reasons.delete(key) : reasons[key] = reason
          result[:suggested] << key
        end

        note = fill(draft, "note", todo_text(todos))
        tech = fill(draft, "technical_features", clean_features(technical_features))
        changed = result[:suggested].any? || note == "saved" || tech == "saved"
        if changed
          draft.merge!("suggested" => suggested, "reasons" => reasons, "suggested_by" => SUGGESTED_BY, "suggested_at" => Time.current.utc.iso8601) if suggested.any?
          raise TooLarge if draft.to_json.bytesize > MAX_BYTES

          ship.update_columns(review_draft: draft, review_draft_updated_at: Time.current, review_draft_updated_by_id: by.id)
        end
        Suggestion.new(**result, note: note, technical_features: tech, changed: changed, draft: draft)
      end
    end

    def parse(key, given)
      given = given.to_h.stringify_keys if given.is_a?(Hash)
      answer = given.is_a?(Hash) ? given["answer"].to_s : given.to_s
      raise Invalid, "The answer for #{key} must be yes or no." unless ANSWERS.include?(answer)

      reason = given.is_a?(Hash) ? given["reason"].to_s.gsub(/[[:cntrl:]]/, " ").squish : ""
      raise Invalid, "Keep the reason for #{key} to #{REASON_MAX} characters." if reason.length > REASON_MAX

      [ answer, reason ]
    end

    # The to-do list as the page's note: one "- " line a to-do (the page's own bullets, which Ships::RequestChanges reads back).
    def todo_text(todos)
      return nil if todos.nil?

      lines = Array(todos).map { |todo| todo.to_s.gsub(/[[:cntrl:]]/, " ").squish }.compact_blank
      raise Invalid, "Ask for up to #{Ship::TODO_MAX} things at a time (this has #{lines.size})." if lines.size > Ship::TODO_MAX

      text = lines.map { |line| "- #{line}" }.join("\n")
      raise Invalid, "The to-do list can be up to #{Ship::CHANGES_MAX} characters." if text.length > Ship::CHANGES_MAX

      text
    end

    def clean_features(text)
      return nil if text.nil?

      text = text.to_s.strip
      raise Invalid, "Keep the technical features to #{Ship::DESCRIPTION_MAX} characters." if text.length > Ship::DESCRIPTION_MAX

      text
    end

    # Puts `value` in the draft's `field` unless a reviewer wrote something else there.
    def fill(draft, field, value)
      return nil if value.nil? || value.empty?
      return "unchanged" if draft[field].to_s == value
      return "kept_reviewers" if draft[field].to_s.strip.present?

      draft[field] = value
      "saved"
    end
  end
end
