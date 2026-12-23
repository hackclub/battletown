module Orders
  # The packing aid for one item: how many unsent orders hold each combination of choices ("12 x Black / M"), biggest first. Counts only, never a
  # person: nothing here names a buyer. An order with no choices (including every order placed before options existed) is the row "No choices made".
  #
  #   list = Orders::PickList.call(item_key: "tshirt")                    # requested and on hold
  #   list = Orders::PickList.call(item_key: "tshirt", statuses: %w[shipped])
  #   list.rows.each { |row| puts "#{row.count} x #{row.text}" }          # list.order_count orders in all, list.item_name
  #
  # Groups are shown in the group order staff set, using the LIVE labels (renaming Black to Jet merges old and new orders under one row, which is what
  # a person packing wants; the order's own pages keep their snapshot). Two orders are the same row when they hold the same option in each group.
  # The statuses are checked against the real list, so a request cannot ask for anything else.
  class PickList
    DEFAULT_STATUSES = %w[requested on_hold].freeze

    # `parts` is [["Colour", "Black"], ["Size", "M"]]; [] means no choices made.
    Row = Data.define(:parts, :count) do
      def text = parts.empty? ? "No choices made" : parts.map(&:last).join(" / ")
    end

    attr_reader :rows, :order_count, :item_name

    def self.call(...) = new(...).call

    # `statuses: nil` (a filter the request left out) is the default; an explicit empty list is an empty list.
    def initialize(item_key:, statuses: DEFAULT_STATUSES)
      @item_key = item_key.to_s
      @statuses = Array(statuses.nil? ? DEFAULT_STATUSES : statuses).map(&:to_s) & Order::STATUSES
    end

    def call
      @item_name = Prize.find(@item_key)&.name
      orders = Order.where(prize_key: @item_key, kind: "purchase", status: @statuses)
      order_ids = orders.pluck(:id)
      picks = OrderOptionSelection.current.where(order_id: orders.select(:id)).pluck(:order_id, :shop_option_group_id, :shop_option_id)
      @order_count = order_ids.size
      @rows = rows_for(picks, order_ids)
      self
    end

    private

    def rows_for(picks, order_ids)
      groups = ShopOptionGroup.where(id: picks.map { |_, group_id, _| group_id }.uniq).pluck(:id, :label, :position).to_h { |id, label, position| [ id, [ label, position ] ] }
      options = ShopOption.where(id: picks.map(&:last).uniq).pluck(:id, :label).to_h # the foreign keys guarantee both rows exist
      by_order = picks.group_by(&:first)
      parts = order_ids.map do |id|
        (by_order[id] || []).sort_by { |_, group_id, _| [ groups[group_id].last, group_id ] }
                            .map { |_, group_id, option_id| [ groups[group_id].first, options[option_id] ] }
      end
      parts.tally.map { |labels, count| Row.new(parts: labels.freeze, count: count) }
           .group_by(&:parts).map { |labels, rows| Row.new(parts: labels, count: rows.sum(&:count)) } # a renamed option merges the old and new orders
           .sort_by { |row| [ -row.count, row.text ] }.freeze
    end
  end
end
