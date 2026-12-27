module Shop
  module Options
    # What Resolver found: the lines an order will hold and what they add to the price. `total_for` is the one pricing function, used by the page
    # (Form) and by every charge, so what is shown and what is charged cannot use different bases.
    Resolution = Data.define(:lines, :options_total) do
      def total_for(base_coins) = base_coins + options_total

      # Sorted [group key, option key] pairs: what two states are compared by.
      def signature = lines.map { |line| [ line.group_key, line.option_key ] }.sort

      def empty? = lines.empty?
    end
  end
end
