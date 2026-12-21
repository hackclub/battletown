module Ships
  # The review page's checklist (app/views/admin/ships/_checklist.html.erb) as data: one yes/no check per thing a reviewer looks at, in the order the
  # page shows them, with what a No asks the player to do. The page adds each check's evidence (links, screenshots, the timeline); the admin MCP
  # server's get_ship reads the same list, so the page and a pre-review never disagree about which checks exist.
  #
  #   Ships::Checklist.call(ship, context)   # context: a Ships::ReviewContext => [Check, ...]
  #
  # A Check:
  #   key          the answer's key in the review draft (`answers`, `suggested`)
  #   question     what the page asks; fail: the to-do a No puts on the Changes needed list
  #   required     approving waits for it to be Yes; severe: a No points the outcome at Reject, and its fail is
  #                the reason the rejection note gives (only the AI check is severe today)
  #   auto         "yes" or "no" when the server answers it itself (the reviewer can change it); auto_source: the check the page answers from the
  #                review activity once it loads ("repo", "commits", "originality")
  #   group        a heading shown above it ("Last time you asked for"); quest_id: the quest a quest check confirms
  #   context      what the page needs for the evidence: { todo:, previous_ship:, ship_number: } for a last-time check, { row:, previous_ship: } for a
  #                quest check, { limits: } for the Lapse check, { compare: } for the new-screenshot check
  class Checklist
    Check = Data.define(:key, :question, :fail, :required, :severe, :auto, :auto_source, :group, :quest_id, :context) do
      def initialize(key:, question:, fail:, required: true, severe: false, auto: nil, auto_source: nil, group: nil, quest_id: nil, context: {}) = super
    end

    def self.call(...) = new(...).call

    def initialize(ship, context)
      @ship = ship
      @context = context
    end

    def call
      [ *asked_checks, name_check, screenshot_check, *new_shot_checks, readme_check, hackatime_check, *lapse_checks, demo_check, demo_updated_check,
        time_check, ai_check, public_repo_check, timeline_check, original_check, *quest_checks ]
    end

    # The ship before this one on the project (history is newest first), or nil.
    def previous_ship
      history = @context.history
      at = history.index { |entry| entry.id == @ship.id }
      at ? history[at + 1] : nil
    end

    private

    def limits = @limits ||= Limits.for(@ship)

    # The ships sent back for changes that this ship's form carried: decided before it was sent, and not answered by a ship sent in between (a ship sent at the
    # same time, before the decision, holds none of their hours). Oldest first.
    def answered_ships
      history = @context.history
      sent = @ship.submitted_at
      return [] unless sent

      sent_before = history.select { |entry| entry.id != @ship.id && entry.submitted_at && (entry.submitted_at < sent || (entry.submitted_at == sent && entry.id < @ship.id)) }
      sent_before.select(&:status_changes_needed?).reject { |asked| DoubleClaimFloor.returned?(asked) }.select do |asked| # a ship the cutoff sent back asked for nothing: the note on this page already says what happened
        asked.reviewed_at && asked.reviewed_at < sent &&
          sent_before.none? { |other| other.id != asked.id && Ship::DECISION_STATUSES.include?(other.status) && other.submitted_at > asked.reviewed_at }
      end.sort_by(&:id)
    end

    # When this ship follows ships sent back for changes, each thing the reviewer asked for then is a check at the top: Yes it was done, No sends it back
    # to the player again. A to-do written as free text is one check with the text as the evidence. A ship approved with "changes for next time" asks the
    # same way, for those to-dos only (its approval and message are not carried).
    def asked_checks
      history = @context.history
      counter = -1
      sources = answered_ships.map do |previous|
        notes = ReviewerNotes.for(previous)
        [ previous, notes.todos.presence || [ notes.quote ].compact ]
      end
      before = previous_ship
      sources << [ before, ReviewerNotes.next_time(before) ] if before&.status_approved?
      sources.flat_map do |previous, asked|
        number = history.size - history.index { |entry| entry.id == previous.id }
        asked.map do |todo|
          Check.new(key: "asked_#{counter += 1}", group: "Last time you asked for", question: todo, fail: todo, context: { todo: todo, previous_ship: previous, ship_number: number })
        end
      end
    end

    def name_check
      Check.new(key: "name", question: "Is this a first and last name, not a handle? A preferred name is fine.",
                fail: "Update your first and last name on Hack Club Auth. Don't use a handle, but a preferred name is fine.")
    end

    def screenshot_check
      Check.new(key: "screenshot", question: "Does this screenshot show the project running?", fail: "Replace the screenshot with one of your project running, not a custom thumbnail")
    end

    def new_shot_checks
      compare = @context.screenshot_compare
      return [] unless compare

      [ Check.new(key: "new_shot", auto: (compare[:same] ? "no" : "yes"), question: "Is this a new screenshot, not the same as last time?",
                  fail: "Replace the screenshot with a new one that shows your project as it is now", context: { compare: compare }) ]
    end

    def readme_check
      Check.new(key: "readme", question: "Does the README describe the project and how to run it?", fail: "Update your README to explain what the project is and how to run it")
    end

    def hackatime_check
      Check.new(key: "hackatime", question: "Does the Hackatime activity look real? No big idle blocks, no time on files that do not exist.",
                fail: "Code with Hackatime running on the project's own files, with no long idle stretches, and ship again")
    end

    # Lapse time is presumed to be art. This check lets the reviewer watch the recordings, count less of the time, and say how much of it was coding.
    def lapse_checks
      return [] unless limits.lapse_recorded.positive?

      [ Check.new(key: "lapse", question: "Is the Lapse time real work on this project, and how much of it was coding?",
                  fail: "Record your Lapse timelapses of work on this project, and tell reviewers which part was coding and which was art", context: { limits: limits }) ]
    end

    def demo_check = Check.new(key: "demo", question: "Does the playable link run?", fail: "Fix your playable link so it opens and runs for anyone")

    def demo_updated_check
      Check.new(key: "demo_updated", question: "Is the playable link updated with the changes described?", fail: "Update your playable link so it includes the changes you describe")
    end

    def time_check
      Check.new(key: "time", question: "Does the time seem right for what is described?",
                fail: "Describe in your ship what you built in those hours, or ship again once the project matches the time")
    end

    # Over a third AI breaks the rule, so a No here is a rejection, not a to-do: the bar picks Reject and the note reads "Rejected:" then this line.
    # (A reviewer can still pick Approve by hand and lower the hours for the AI.)
    AI_REJECTION = "Your project breaks our rule that at most a third of a project can be made with AI. You're free to ship a project you coded yourself though :)"

    def ai_check
      Check.new(key: "ai", question: "Was this made with a third or less AI?", severe: true, auto: (limits.over_third? ? "no" : nil), fail: AI_REJECTION)
    end

    def public_repo_check
      Check.new(key: "public_repo", auto_source: "repo", question: "Is the repository public?", fail: "Make your repository public, or fix the link, so reviewers can see the code")
    end

    def timeline_check
      Check.new(key: "timeline", auto_source: "commits", question: "Are they committing about once every hour?",
                fail: "Commit as you work, about once every hour of coding, so the history shows the project growing and not one big upload")
    end

    def original_check
      Check.new(key: "original", auto_source: "originality", question: "Is it original: not a fork, a template, a copy or already shipped elsewhere?",
                fail: "Build your own project, not a copy, fork or one you already shipped")
    end

    # One check per quest the player attached (not one already counted or confirmed): Yes ticks that quest's confirmation in the approve form, so it
    # pays. No means "approve without this quest": the check is not required, so it neither blocks Approve nor moves the bar to Changes needed, and
    # its confirmation stays unticked (the quest pays nothing). When something else fails, its fail line can still go in the Changes needed note.
    def quest_checks
      previous = previous_ship
      @context.attached_quests.reject { |row| row.confirmed? || @context.already_counted.include?(row.quest_id) }.map do |row|
        title = row.quest.title
        Check.new(key: "quest_#{row.quest_id}", quest_id: row.quest_id, question: "Did they really do the \"#{title}\" quest?", required: false,
                  fail: "Add what the \"#{title}\" quest asks for to your project and say where, or remove the quest from your ship",
                  context: { row: row, previous_ship: previous })
      end
    end
  end
end
