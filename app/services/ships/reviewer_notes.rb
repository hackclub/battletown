module Ships
  # The reviewer's notes on a ship that needs changes, for the next ship's form ("Did you do these?") and the ship page.
  # A reviewer writes them as a to-do list (Ships::RequestChanges stores one text per to-do in `review_todos`), so each is a box to tick with the to-do
  # itself as its label. A ship from before the list existed, or any ship whose notes are free text (`rejection_reason` only), is NOT cut into
  # sentences: its words are shown as a quote above ONE box, "I did what the reviewer asked". The one exception is text that already is a list (it
  # starts with a list marker, "- one - two", "1. one 2. two", "* one"), which is split at its markers.
  module ReviewerNotes
    CONFIRM_ALL = "I did what the reviewer asked".freeze
    MIN_LENGTH = 4
    DASHBOARD_SHOWN = 5 # to-dos in sight on the dashboard before "Show all N"
    MAX_ITEMS = Ship::TODO_MAX
    LIST_START = /\A(?:[-*•]|\d{1,2}[.)])\s+/
    BULLET = /(?:\A|\s)(?:[-*•]|\d{1,2}[.)])\s+/

    # `todos`: the to-dos (empty for free text); `quote`: the reviewer's own words when they are free text, else nil.
    Notes = Data.define(:todos, :quote) do
      # The labels of the boxes to tick: each to-do, or the single confirmation for free text.
      def checks = todos.any? ? todos : [ CONFIRM_ALL ]
    end

    module_function

    def for(ship)
      return Notes.new(todos: ship.review_todos.map(&:to_s), quote: nil) if ship.review_todos.present?

      text = ship.rejection_reason.to_s.squish
      list = list_items(text)
      list ? Notes.new(todos: list, quote: nil) : Notes.new(todos: [], quote: text.presence)
    end

    # What a reviewer asked for next time when they approved the ship (`next_time_todos`): each is a box to tick on the next ship, like a to-do above.
    def next_time(ship) = ship.next_time_todos.map(&:to_s).compact_blank

    # The pieces of a text that is a marked list; nil when it is not one (or the pieces would be too small or too many).
    def list_items(text)
      return unless text.match?(LIST_START)

      pieces = text.split(BULLET).map(&:strip).compact_blank
      pieces if pieces.size > 1 && pieces.size <= MAX_ITEMS && pieces.all? { |piece| piece.length >= MIN_LENGTH }
    end
  end
end
