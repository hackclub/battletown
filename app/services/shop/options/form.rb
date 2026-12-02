module Shop
  module Options
    # What a page shows for the choices on an item or on an order: the groups, which option each has picked, the price in words and the total. Read-only
    # and built from the per-request catalogue, so it is for RENDERING only: every charge is decided again from fresh rows (Resolver) under the lock, and
    # the page's `expected_coins` is what makes a price that moved in between refuse instead of charge.
    #
    #   Shop::Options::Form.for_item(prize, picks: { "colour" => "red" })   # the item page (picks that do not resolve are ignored)
    #   Shop::Options::Form.for_order(order)                                # the order's current picks, to change them
    #   Shop::Options::Form.for_order(order, picks: { "size" => "l" })      # a changed state (a group left out stays as it is, like the service)
    #
    # The total uses the one pricing function (Resolution#total_for) the purchase uses. A pick an order already holds counts at the price it was
    # agreed at, even if staff re-priced or archived the option since; an archived held pick is shown as `retired` so it can be kept, not newly chosen.
    class Form
      attr_reader :groups, :base_coins, :revision

      def self.for_item(prize, picks: {}) = new(prize: prize, base_coins: prize&.coins.to_i, held: [], picks: Params.parse(picks), revision: 0, paid: 0)

      def self.for_order(order, picks: nil)
        held = order.option_lines
        new(prize: order.prize, base_coins: order.base_price, held: held, picks: picks.nil? ? nil : Params.parse(picks), revision: order.options_revision,
            paid: order.coins)
      end

      def initialize(prize:, base_coins:, held:, picks:, revision:, paid:)
        @base_coins = base_coins
        @revision = revision
        @paid = paid
        @held = held.index_by(&:group_key)
        shown = prize ? prize.option_groups.select(&:offered?) : []
        @groups = shown.map { |group| form_group(group, picks) }.freeze
        shown_keys = shown.map(&:key)
        @carried = held.reject { |line| shown_keys.include?(line.group_key) } # groups no longer offered: they stay as they are
        @chosen = chosen_lines
      end

      # Base price plus the deltas of what is chosen (and of what the order keeps in groups that are no longer offered).
      def total = Resolution.new(lines: [], options_total: chosen_total).total_for(base_coins)

      # How much more (plus) or less (minus) than the order holds now; 0 for an item.
      def difference = @paid.zero? ? 0 : total - @paid

      # Does the chosen state differ from what the order holds (for an item: has anything been chosen)?
      def changed? = chosen_signature != @held.values.map { |line| [ line.group_key, line.option_key ] }.sort

      def offered? = groups.any?

      private

      def form_group(group, picks)
        held = @held[group.key]
        selected = selected_key(group, held, picks)
        options = group.options.select { |option| option.active? || option.key == held&.option_key }
        form_options = options.map { |option| form_option(group, option, held, selected) }
        FormGroup.new(key: group.key, label: group.label, required: group.required?, options: form_options.freeze, selected_key: selected,
                      field_name: "options[#{group.key}]", legend_id: "shop-option-#{group.key}-legend")
      end

      # The key picked, if it still names an option of the group that may be picked (active, or the one the order holds). A pick that does not
      # resolve is ignored, like a group the request says nothing about: the order's own pick (nothing, for an item). "" is "no choice".
      def selected_key(group, held, picks)
        picked = picks&.[](group.key)
        return held&.option_key if picked.nil?
        return nil if picked.empty?

        pickable = group.options.any? { |option| option.key == picked && (option.active? || option.key == held&.option_key) }
        pickable ? picked : held&.option_key
      end

      def form_option(group, option, held, selected)
        kept = held&.option_key == option.key
        delta = kept ? held.coins_delta : option.coins_delta
        FormOption.new(key: option.key, label: option.label, coins_delta: delta, selected: option.key == selected, retired: !option.active?,
                       input_id: "shop-option-#{group.key}-#{option.key}", price_text: price_text(delta))
      end

      def price_text(delta) = delta.positive? ? "+#{delta} #{'coin'.pluralize(delta)}" : nil

      def chosen_lines
        groups.filter_map do |group|
          option = group.options.find(&:selected?)
          [ group.key, option.key, option.coins_delta ] if option
        end
      end

      def chosen_signature = (@chosen.map { |key, option, _| [ key, option ] } + @carried.map { |line| [ line.group_key, line.option_key ] }).sort

      def chosen_total = @chosen.sum { |_, _, delta| delta } + @carried.sum(&:coins_delta)
    end
  end
end
