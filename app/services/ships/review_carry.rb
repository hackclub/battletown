module Ships
  # Answers a reviewer gave on an earlier ship of the same project that still hold because their input has not changed. Only a Yes carries, only for
  # checks about something that can stay the same between ships (the name, the README, the demo link); a check about the new work (screenshot, hours,
  # AI, commits, the demo showing the new changes) is always asked again, and "public repository" and "original" are read from GitHub every time.
  module ReviewCarry
    NOTES = { "demo" => "the demo may still need a look for new changes" }.freeze
    CARRYABLE = %w[name readme demo].freeze

    module_function

    # Digests, not the values: the record lives in the database (and its SQL in the log), and a name or a link is personal data.
    def digest(value) = value.to_s.empty? ? "" : Digest::SHA256.hexdigest(value.to_s)[0, 16]

    def inputs(ship) = { "name" => digest(ship.user.display_name), "demo" => digest(ship.demo_url), "repo" => digest(ship.repo_url) }

    # What to keep when a ship is decided: its Yes answers for the carryable checks, and the inputs they were given about.
    def record(ship)
      draft = ship.review_draft || {}
      answers = (draft["answers"] || {}).select { |key, answer| CARRYABLE.include?(key) && answer == "yes" }
      readme = draft.dig("inputs", "readme")
      { "answers" => answers, "inputs" => inputs(ship).merge(readme.nil? ? {} : { "readme" => readme }), "facts" => facts(draft), "prereview" => prereview(ship), "final" => final(ship, draft) }.compact
    end

    FINAL_TEXTS = %w[note approval_message next_time_todos technical_features].freeze

    # What the reviewer had on the page when they pressed Send, kept next to Claude's frozen suggestions ("prereview") so the two can be compared later: every check's final
    # answer (the draft's own answers over the page's `inputs.checks`, which also hold the ones accepted from a suggestion) and the draft's texts (the to-do note, approval
    # message, next-time to-dos and technical features as typed). Whitelisted to check keys and the four text fields, capped like the draft itself.
    def final(ship, draft)
      inputs = draft["inputs"].is_a?(Hash) ? draft["inputs"] : {}
      checks = inputs["checks"].is_a?(Hash) ? inputs["checks"] : {}
      given = draft["answers"].is_a?(Hash) ? draft["answers"] : {}
      answers = checks.merge(given).select { |key, answer| key.to_s.match?(/\A[a-z]+(_\d{1,3})?\z/) && ReviewDraft::ANSWERS.include?(answer) }
      texts = FINAL_TEXTS.to_h { |field| [ field, draft[field].to_s.first(Ship::CHANGES_MAX) ] }.compact_blank
      return nil if answers.empty? && texts.empty?

      { "answers" => answers, "outcome" => ship.status }.merge(texts)
    end

    # Claude's frozen suggestions (Ships::ReviewDraft.freeze_prereview), carried over so they outlive the cleared draft and can be compared with the decision.
    def prereview(ship)
      frozen = ship.review_record.is_a?(Hash) ? ship.review_record["prereview"] : nil
      frozen.presence if frozen.is_a?(Hash)
    end

    # The checks a reviewer's page showed when the ship was decided, as the Unified YSWS justification reads them (UnifiedYsws::Justification): every
    # check's final answer, the commit count in the window, what GitHub said about the repository and what the originality check found. The review page
    # sends them in the draft's `inputs` (the draft itself is cleared on a decision), so they are the reviewer's screen as it was, whitelisted here.
    FACT_CHECKS = %w[name screenshot new_shot readme hackatime lapse demo demo_updated time ai public_repo timeline original].freeze
    FACT_REPO = %w[public private unknown other].freeze
    FACT_ORIGINALITY = %w[clear flagged].freeze

    def facts(draft)
      inputs = draft["inputs"].is_a?(Hash) ? draft["inputs"] : {}
      checks = inputs["checks"].is_a?(Hash) ? inputs["checks"] : {}
      checks = checks.select { |key, answer| (FACT_CHECKS.include?(key) || key.match?(/\Aasked_\d{1,2}\z/)) && ReviewDraft::ANSWERS.include?(answer) }
      commits = Integer(inputs["commits"], exception: false)
      {
        "checks" => checks,
        "commits" => (commits if commits && commits.between?(0, 100_000)),
        "commits_self_reported" => (true if inputs["commits_self_reported"] == true),
        "repo" => (inputs["repo"] if FACT_REPO.include?(inputs["repo"])),
        "originality" => (inputs["originality"] if FACT_ORIGINALITY.include?(inputs["originality"]))
      }.compact
    end

    # { from: ship number, answers: { key => note }, readme: size | nil } from the latest earlier ship of this project with a record, or nil.
    # `history` is the project's ships newest first (their position gives the ship number).
    def for(ship, history)
      earlier = history.select { |other| other.id != ship.id && other.submitted_at && ship.submitted_at && other.submitted_at < ship.submitted_at && other.review_record.present? && other.review_record["answers"].present? }
      previous = earlier.max_by(&:submitted_at)
      return nil unless previous

      saved = previous.review_record["answers"]
      before = previous.review_record["inputs"] || {}
      now = inputs(ship)
      answers = {}
      answers["name"] = nil if saved["name"] == "yes" && before["name"].present? && before["name"] == now["name"]
      answers["demo"] = NOTES["demo"] if saved["demo"] == "yes" && before["demo"].present? && before["demo"] == now["demo"]
      readme = (before["readme"] if saved["readme"] == "yes" && before["repo"] == now["repo"])
      return nil if answers.empty? && readme.nil?

      { from: history.size - history.index { |other| other.id == previous.id }, answers: answers, readme: readme }
    end
  end
end
