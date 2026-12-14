module Ships
  # Staff asking for CHANGES on a submitted ship, the soft outcome of a review (the hard one is Ships::Reject). The reviewer's notes are a to-do list for
  # the player's next ship, one thing per line ("Make the demo link open the game"), stored as `review_todos` (and, joined, as `rejection_reason`, which
  # every page that shows a ship's reason reads). The ship's hours are free again, so the player fixes the list and ships the same hours as a NEW ship,
  # except when the ship's boss had already been defeated (hours_spent, see Ships::Reject). Emits `ship_changes_needed.battletown`.
  module RequestChanges
    Invalid = Reject::Invalid
    OwnShip = Reject::OwnShip

    module_function

    # A line break inside one to-do travels in the note as U+2028 (LINE SEPARATOR), because a real newline starts the next to-do. The stored to-do holds a
    # real "\n" for it (shown as a line break to the teen, a space wherever the to-do is one line).
    BREAK = "\u2028".freeze

    # The to-dos from a quick reason (it leads the list) and the reviewer's lines. Each line loses a list marker ("- ", "1. ", "* "). Raises Invalid when
    # there is nothing, when there are more than Ship::TODO_MAX, or when the joined text is over Ship::CHANGES_MAX characters.
    def todos_from(preset:, note:, config: Config.current)
      preset = preset.to_s.squish
      preset = "" unless config.changes_needed_reasons.include?(preset)
      lines = note.to_s.split(/\r\n?|\n/).map { |line| todo_from(line) }.compact_blank
      todos = Ships::TodoText.unique([ preset.presence, *lines ].compact) # the same to-do twice is one
      raise Invalid, "Write what they should fix: one thing per line." if todos.empty?
      raise Invalid, "Ask for up to #{Ship::TODO_MAX} things at a time (this has #{todos.size})." if todos.size > Ship::TODO_MAX
      raise Invalid, "The list can be up to #{Ship::CHANGES_MAX} characters (this one is #{reason_from(todos).length})." if reason_from(todos).length > Ship::CHANGES_MAX

      todos
    end

    # One to-do from a note line: the list marker goes, each piece between breaks is squished (U+2028 is turned into a break BEFORE squish, which reads it as
    # a space), blank pieces go, and the pieces are joined with "\n".
    def todo_from(line)
      line.sub(/\A\s*(?:[-*•]|\d{1,2}[.)])\s+/, "").split(BREAK).map(&:squish).compact_blank.join("\n")
    end

    # The one-line text kept in `rejection_reason`: a break inside a to-do is a space.
    def reason_from(todos) = todos.map(&:squish).join("; ")

    def call(ship:, reviewer:, todos:, now: Time.current)
      Reject.decide(ship: ship, reviewer: reviewer, status: "changes_needed", reason: reason_from(todos), todos: todos, now: now)
    end
  end
end
