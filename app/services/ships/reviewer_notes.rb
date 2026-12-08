module Ships
  # The reviewer's notes on a rejected ship, as a short list of things to fix, for the next ship's form ("From the reviewer"). A rejection is stored as
  # ONE squished line (Ship#rejection_reason: Ships::Reject.reason_from joins a quick reason and the reviewer's own words with ": "), so there are no
  # line breaks to split on. The split is, in order:
  #   1. the quick reason (one of Ships::Config#rejection_reasons) is its own item, then the rest is split by 2. and 3.;
  #   2. a note written as a list ("- one - two", "1. one 2. two", "* one") is split at its markers;
  #   3. a note of several sentences is split at the end of each sentence.
  # Anything that would mangle (an abbreviation like "e.g.", a piece under MIN_LENGTH characters, or more than MAX_ITEMS items) stays ONE item.
  module ReviewerNotes
    MIN_LENGTH = 12
    MAX_ITEMS = 8
    BULLET = /(?:\A|\s)(?:[-*•]|\d{1,2}[.)])\s+/
    ABBREVIATION = /\b(?:e\.g|i\.e|etc|vs|approx|incl)\./i

    module_function

    def items(reason, config: Config.current)
      text = reason.to_s.squish
      return [] if text.empty?

      preset = config.rejection_reasons.find { |reason_text| text == reason_text || text.start_with?("#{reason_text}: ") }
      rest = preset ? text.delete_prefix(preset).delete_prefix(":").strip : text
      [ preset, *split(rest) ].compact_blank
    end

    def split(text)
      return [] if text.blank?

      pieces = text.match?(/\A(?:[-*•]|\d{1,2}[.)])\s+/) ? text.split(BULLET).map(&:strip).compact_blank : sentences(text)
      pieces.size > 1 && pieces.size <= MAX_ITEMS && pieces.all? { |piece| piece.length >= MIN_LENGTH } ? pieces : [ text ]
    end

    def sentences(text)
      return [ text ] if text.match?(ABBREVIATION)

      text.split(/(?<=[.!?])\s+(?=[A-Z0-9"'(])/)
    end
  end
end
