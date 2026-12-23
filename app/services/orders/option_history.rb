module Orders
  # What the choices on one order were and how they changed, for the staff order page: "Colour: Black", then per change "Colour: Black to Red".
  # Built only from the order's own copy of its choices (OrderOptionSelection), so a label renamed or archived since changes nothing here.
  # A change is found by its revision: the rows it wrote have that `revision`, the rows it replaced carry it as `superseded_at_revision`.
  # Nothing here names a person.
  class OptionHistory
    Change = Data.define(:group_label, :from, :to) do
      def text = "#{group_label}: #{from || 'no choice'} to #{to || 'no choice'}"
    end

    # The coins an options change settled, in words for the page: "+5 coins" (the buyer paid more), "5 coins back" or "no change in price".
    def self.coins_text(coins_change)
      coins = coins_change.to_i
      return "no change in price" if coins.zero?

      coins.positive? ? "+#{coins} #{'coin'.pluralize(coins)}" : "#{-coins} #{'coin'.pluralize(-coins)} back"
    end

    def initialize(order)
      @rows = order.option_selections.sort_by { |row| [ row.group_position, row.group_key, row.revision ] }
    end

    # Did the order ever have choices?
    def any? = @rows.any?

    # What was chosen when the order was placed ("Colour: Black; Size: M"), nil when nothing was.
    def ordered_text = @rows.select { |row| row.revision.zero? }.map { |row| "#{row.group_label}: #{row.option_label}" }.join("; ").presence

    # The groups a given change touched, in group order.
    def changes_for(revision)
      groups = @rows.select { |row| row.revision == revision || row.superseded_at_revision == revision }.group_by(&:group_key)
      groups.values.map do |rows|
        before = rows.find { |row| row.superseded_at_revision == revision }
        after = rows.find { |row| row.revision == revision }
        Change.new(group_label: (after || before).group_label, from: before&.option_label, to: after&.option_label)
      end
    end
  end
end
