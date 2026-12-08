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
      { "answers" => answers, "inputs" => inputs(ship).merge(readme.nil? ? {} : { "readme" => readme }) }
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
