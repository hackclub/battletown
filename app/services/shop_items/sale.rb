# A shop sale from a price list, for `bin/rails shop:sale:apply` and `shop:sale:end` (lib/tasks/shop_sale.rake). The list is a YAML file in
# config/shop_sales/ that names each item with the price it has now and its sale price:
#
#   items:
#     - { key: framework_grant, from: 40, to: 25 }
#
# Starting puts each item on sale: `was_coins` becomes the price it had (`from`) and `coins` the sale price (`to`). Ending puts every item that is on
# sale back: `coins` from `was_coins`, and `was_coins` cleared. Both are all or nothing: every line is checked first and one problem refuses the
# whole list, then every row changes in one transaction under row locks, with the same `shop_item_updated` audit row a staff edit writes
# (AdminAudit.record_system!: no staff member, `by: "system"`). `lock_version` moves with each change, so a staff member editing an item at the
# same moment gets the usual "someone else changed it".
#
# Refused: a key that is not in the shop, an archived item, the free signup item, a key listed twice, a sale price that is not a whole number
# of coins below the current price, and a `from` that is not the item's price now (the list is out of date: the item changed since it was
# written). An item already on sale at exactly this list's prices is left alone, so running the same list twice changes nothing the second
# time; any other item already on sale is refused (end the sale first), so a sale never stacks on a sale.
#
# Only `coins` and `was_coins` change. Orders copy `coins` when they are made, so nothing here changes an order, a charge or a refund.
module ShopItems
  module Sale
    # One item in a plan: its key, its price and old price now, and after (the same when `status` is :unchanged).
    Line = Data.define(:key, :coins, :was_coins, :new_coins, :new_was_coins, :status) do
      def change? = status == :change
    end

    # What a run would do: the lines in list order, and the reasons it would refuse (empty when it can go ahead).
    Plan = Data.define(:lines, :problems) do
      def ok? = problems.empty?
    end

    Refused = Class.new(StandardError)

    APPLY_SOURCE = "shop:sale:apply".freeze
    END_SOURCE = "shop:sale:end".freeze

    module_function

    # When the sale ends (config/shop_sale.yml), nil for no end. After it, old prices are no longer shown; prices stay as they are.
    def ends_at
      return @ends_at if defined?(@ends_at)

      raw = Rails.application.config_for(:shop_sale)[:ends_at].presence
      @ends_at = raw && Time.iso8601(raw.to_s)
    end

    def reset! = remove_instance_variable(:@ends_at) if defined?(@ends_at)

    # Whether a sale is showing now: there is no end, or it has not come yet.
    def live?(now = Time.current) = ends_at.nil? || now < ends_at

    # The price list in a file: [{ key:, from:, to: }]. Raises Refused when the file is missing or is not that shape.
    def read(path)
      raise Refused, "No price list at #{path}" unless path.present? && File.file?(path)

      items = YAML.safe_load_file(path)&.fetch("items", nil)
      raise Refused, "#{path} needs an `items:` list of { key:, from:, to: }" unless items.is_a?(Array) && items.all?(Hash)

      items.map { |row| { key: row["key"].to_s, from: row["from"], to: row["to"] } }
    rescue Psych::Exception => error
      raise Refused, "#{path} is not valid YAML (#{error.message.lines.first&.strip})"
    end

    # What starting the sale in `list` would do, from the rows as they are now. Writes nothing.
    def plan_start(list, items: current_items(list))
      problems = []
      seen = Set.new
      lines = list.filter_map do |row|
        key = row[:key]
        item = items[key]
        problem = start_problem(row, item, duplicate: !seen.add?(key))
        if problem
          problems << "#{key.presence || '(no key)'}: #{problem}"
          next
        end

        if item.was_coins == row[:from] && item.coins == row[:to]
          Line.new(key: key, coins: item.coins, was_coins: item.was_coins, new_coins: item.coins, new_was_coins: item.was_coins, status: :unchanged)
        else
          Line.new(key: key, coins: item.coins, was_coins: item.was_coins, new_coins: row[:to], new_was_coins: item.coins, status: :change)
        end
      end
      problems << "The list has no items" if list.empty?
      Plan.new(lines: lines, problems: problems)
    end

    # Starts the sale: checks again under row locks and changes every row, or none. Returns the Plan it carried out; raises Refused with the
    # problems when the list cannot be applied as a whole.
    def start!(list)
      ShopItem.transaction do
        items = current_items(list, lock: true)
        plan = plan_start(list, items: items)
        raise Refused, plan.problems.join("\n") unless plan.ok?

        carry_out(plan, items, source: APPLY_SOURCE)
      end
    end

    # What ending every sale would do: each item on sale, back to its old price. Writes nothing.
    def plan_end(items: on_sale_items)
      lines = items.values.map do |item|
        Line.new(key: item.key, coins: item.coins, was_coins: item.was_coins, new_coins: item.was_coins, new_was_coins: nil, status: :change)
      end
      Plan.new(lines: lines, problems: [])
    end

    # Ends every sale in one transaction. Returns the Plan it carried out (no lines when nothing was on sale).
    def end!
      ShopItem.transaction do
        items = on_sale_items(lock: true)
        carry_out(plan_end(items: items), items, source: END_SOURCE)
      end
    end

    def start_problem(row, item, duplicate:)
      return "listed more than once" if duplicate
      return "not in the shop (no item has this key)" if item.nil?
      return "is the free signup item, which is never on sale" if item.free_signup?
      return "is archived" unless item.active
      return "`from` and `to` must be whole numbers of coins" unless row[:from].is_a?(Integer) && row[:to].is_a?(Integer)
      return "the sale price #{row[:to]} must be more than 0" unless row[:to].positive?
      return "the sale price #{row[:to]} is not below the price #{row[:from]}" unless row[:to] < row[:from]
      return if item.was_coins == row[:from] && item.coins == row[:to] # already on sale at these prices

      return "is already on sale (#{item.coins}, was #{item.was_coins}): end that sale first" if item.was_coins
      return "costs #{item.coins} now, not #{row[:from]}: the list is out of date" unless item.coins == row[:from]

      nil
    end

    # `items` are the rows the plan was made from, locked: { key => ShopItem }.
    def carry_out(plan, items, source:)
      plan.lines.select(&:change?).each do |line|
        item = items.fetch(line.key)
        item.update!(coins: line.new_coins, was_coins: line.new_was_coins)
        AdminAudit.record_system!(action: "shop_item_updated", subject: item,
                                  metadata: { changed: "coins was_coins", coins_before: line.coins, coins_after: line.new_coins,
                                              was_coins_before: line.was_coins, was_coins_after: line.new_was_coins, source: source })
      end
      plan
    end

    # { key => ShopItem } for the keys in the list (no picture bytes). Locked FOR UPDATE inside start!.
    def current_items(list, lock: false)
      scope = ShopItem.without_content.where(key: list.map { |row| row[:key] }).order(:id)
      (lock ? scope.lock : scope).index_by(&:key)
    end

    # { key => ShopItem } for every item on sale, in shop order. Locked FOR UPDATE inside end!.
    def on_sale_items(lock: false)
      scope = ShopItem.without_content.where.not(was_coins: nil).in_order
      (lock ? scope.lock : scope).index_by(&:key)
    end
  end
end
