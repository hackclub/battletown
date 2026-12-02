module Orders
  # The staff queue's search box: what narrows `scope` to the orders a few words describe. Each word (split on spaces, commas and "/") must match
  # the item's name, or a choice the order holds NOW (its own snapshot, never the live catalogue) at the start of a word of its label, or the whole
  # name of one of its groups. So "Black / XL" and "black xl" find a Black, XL order, "colour" finds anything with a colour and "8bitdo" finds the
  # item. Only the START of a word counts for a choice, and a group needs its whole name, because "l" would otherwise match "Black" and "Colour" and
  # "black l" would find every black order whatever its size. The item's name is searched anywhere in it from NAME_INSIDE letters (so "bitdo" still
  # finds "8BitDo"), but a shorter word, which is how a size is typed, must start a word of it: "l" sits inside "Battletown" and "Club", and would
  # otherwise match every order for that item. A lone "#123" or "123" is also an order number.
  # Never a person: no name, email or Slack id is searched. One query, whatever the number of words (an EXISTS per word, no N+1), and `%`, `_` and `\`
  # in a word are plain characters. Orders::Search.call(scope, "black xl") => scope
  class Search
    WORDS_MAX = 6 # the box takes 60 characters, so this only bounds what a string of one-letter words could ask of the database
    NAME_INSIDE = 3 # letters from which a word may be found in the middle of an item's name
    SPLIT = %r{[\s/,]+}
    # Where a word of a label or a name may begin: its start, or after a space, a slash ("S/M", "Black/Red") or a hyphen ("T-shirt").
    STARTS = { start: "", after_space: "% ", after_slash: "%/", after_hyphen: "%-" }.freeze

    def self.starts_a_word(column) = STARTS.keys.map { |bind| "#{column} ILIKE :#{bind}" }.join(" OR ")

    CHOICE_MATCH = "EXISTS (SELECT 1 FROM order_option_selections s WHERE s.order_id = orders.id AND s.superseded_at_revision IS NULL " \
                   "AND ((#{starts_a_word('s.option_label')}) OR s.group_label ILIKE :whole))".freeze
    NAME_START = "(#{starts_a_word('orders.prize_name')})".freeze

    def self.call(...) = new(...).call

    def initialize(scope, term)
      @scope = scope
      @term = term.to_s.squish
    end

    def call
      words = @term.split(SPLIT).reject(&:empty?).first(WORDS_MAX)
      return @scope.none if words.empty?

      matches = words.map { |word| match_word(word) }
      found = Order.where(matches.join(" AND "))
      number = @term.delete_prefix("#")
      found = found.or(Order.where(id: number.to_i)) if number.match?(/\A\d{1,12}\z/)
      @scope.merge(found)
    end

    private

    # `like` has its own % and _ escaped.
    def match_word(word)
      like = Order.sanitize_sql_like(word)
      binds = STARTS.to_h { |bind, lead| [ bind, "#{lead}#{like}%" ] }.merge(like: "%#{like}%", whole: like)
      name = word.length >= NAME_INSIDE ? "orders.prize_name ILIKE :like" : NAME_START
      Order.sanitize_sql_array([ "(#{name} OR #{CHOICE_MATCH})", binds ])
    end
  end
end
