module Shop
  # Choices on a shop item: colour, size and the like (plans/shop-options.md). One group is one single choice (a radio or a select), an option may add
  # coins (a surcharge, never a discount), and an order is one unit, so the total is the item's price plus the deltas of the options chosen, charged once.
  #
  #   Shop::Options.parse(params[:options])        the only reader of the request's choices: { "colour" => "black", "size" => "" }
  #   Shop::Options::Resolver.call(...)            what the choices are right now and cost, from fresh rows, inside a transaction (money is decided here)
  #   Shop::Options::Form.for_item / for_order     what a page shows (from the per-request catalogue; never used to decide a charge)
  #
  # Everything that goes wrong is a Shop::OptionsError (a Shop::Error with a friendly message).
  module Options
    MAX_GROUPS_PER_ITEM = ShopOptionGroup::MAX_PER_ITEM
    MAX_OPTIONS_PER_GROUP = ShopOption::MAX_PER_GROUP
    LABEL_MAX = ShopOptionText::LABEL_MAX
    KEY_FORMAT = ShopOptionText::KEY_FORMAT

    # One choice in the state an order has (or is about to have). The labels and delta are what the order will remember: for a pick the buyer
    # already holds (`kept`) they are the order's own snapshot, not what the catalogue says now.
    Line = Data.define(:group_id, :group_key, :group_label, :group_position, :option_id, :option_key, :option_label, :coins_delta, :kept) do
      def kept? = kept == true

      # The order's own (unsaved) copy of this choice.
      def selection_for(order, revision)
        OrderOptionSelection.new(order: order, shop_option_group_id: group_id, shop_option_id: option_id, group_key: group_key, group_label: group_label,
                                 group_position: group_position, option_key: option_key, option_label: option_label, coins_delta: coins_delta,
                                 revision: revision)
      end
    end

    # What a page shows for one group and one option. `retired` is an option staff archived that the order still holds (kept, never newly chosen).
    # `price_text` is the price in words ("+5 coins"), nil when the choice adds nothing.
    FormGroup = Data.define(:key, :label, :required, :options, :selected_key, :field_name, :legend_id) do
      def required? = required == true
    end
    FormOption = Data.define(:key, :label, :coins_delta, :selected, :retired, :input_id, :price_text) do
      def selected? = selected == true

      def retired? = retired == true
    end

    module_function

    def parse(raw) = Params.parse(raw)
  end
end
