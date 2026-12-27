# A shop sale from a price list, for `bin/rails shop:sale:apply` and `shop:sale:end` (lib/tasks/shop_sale.rake). The list is a YAML file in
# config/shop_sales/ that names each item with the price it has now and its sale price, and, for an item with choices that add coins (the $50
# Steam card), each choice's extra coins now and on sale:
#
#   items:
#     - { key: framework_grant, from: 40, to: 25 }
#     - { key: steam_gift_card_25, from: 100, to: 63, options: { amount: { usd_50: { from: 100, to: 62 } } } }
#     - { key: tshirt, options: { colour: { red: { from: 10, to: 5 } } } }   # only a choice on sale: the item's own price is left alone
#
# Starting puts each item on sale: `was_coins` becomes the price it had (`from`) and `coins` the sale price (`to`); each choice listed the same way,
# `was_coins_delta` and `coins_delta`. Ending puts everything on sale back: `coins` from `was_coins` and each choice's `coins_delta` from
# `was_coins_delta`, the old values cleared. Both are all or nothing: every line is checked first and one problem refuses the whole list, then
# every row changes in one transaction under row locks (items, then their options), with the same `shop_item_updated` / `shop_option_updated`
# audit row a staff edit writes (AdminAudit.record_system!: no staff member, `by: "system"`). `lock_version` moves with each change, so a staff
# member editing an item or a choice at the same moment gets the usual "someone else changed it".
#
# Refused: a key that is not in the shop, an archived item, the free signup item, a key listed twice, a sale price that is not a whole number
# of coins below the current price, and a `from` that is not the item's price now (the list is out of date: the item changed since it was
# written). The same for a choice: one the item does not have, an archived choice or group, a sale surcharge that is not a whole number of coins
# (0 or more) below the current one, a `from` that is not its surcharge now. An item or choice already on sale at exactly this list's prices is
# left alone, so running the same list twice changes nothing the second time; any other one already on sale is refused (end the sale first), so a
# sale never stacks on a sale.
#
# Only `coins`, `was_coins`, `coins_delta` and `was_coins_delta` change. Orders copy `coins` and `coins_delta` when they are made, so nothing here
# changes an order, a charge or a refund.
module ShopItems
  module Sale
    # One item in a plan: its key, its price and old price now, and after (the same when `status` is :unchanged), and its choices' lines. `status` is
    # about the item's own price; `change?` is true when the item or any of its choices changes.
    Line = Data.define(:key, :coins, :was_coins, :new_coins, :new_was_coins, :status, :options) do
      def initialize(key:, coins:, was_coins:, new_coins:, new_was_coins:, status:, options: [])
        super
      end

      def item_change? = status == :change

      def change? = item_change? || options.any?(&:change?)

      # How many rows it changes: the item and each choice.
      def changes = (item_change? ? 1 : 0) + options.count(&:change?)
    end

    # One choice in a plan: its group and option keys, its extra coins and old extra coins now, and after.
    OptionLine = Data.define(:group_key, :option_key, :coins_delta, :was_coins_delta, :new_coins_delta, :new_was_coins_delta, :status) do
      def change? = status == :change
    end

    # What a run would do: the lines in list order, and the reasons it would refuse (empty when it can go ahead).
    Plan = Data.define(:lines, :problems) do
      def ok? = problems.empty?

      def changes = lines.sum(&:changes)
    end

    Refused = Class.new(StandardError)

    APPLY_SOURCE = "shop:sale:apply".freeze
    END_SOURCE = "shop:sale:end".freeze
    OPTIONS_SHAPE = "`options:` must be { group_key: { option_key: { from:, to: } } }".freeze
    CACHE_FOR = 5.minutes

    # What this request (or job) already read about the ships; Rails clears it between requests.
    class Memo < ActiveSupport::CurrentAttributes
      attribute :reviews
    end

    module_function

    # When the sale stops showing, nil while that is not known yet (the owner, 2026-12-24). A fixed `ends_at` in config/shop_sale.yml wins. Without
    # one the sale stays on until every ship sent in by `ships_by` has been reviewed, then `grace_days` more: nil before `ships_by` and while such a
    # ship waits, else the later of `ships_by` and the last of those reviews, plus the grace. Sent back for changes counts as reviewed; sending it
    # in again after `ships_by` does not count. Only real people's ships count (User.analytics_included), so a staff or test ship cannot hold the
    # sale open. After the end, old prices are no longer shown; charged prices stay as they are until staff run `shop:sale:end`.
    def ends_at(now = Time.current)
      return settings[:ends_at] if settings[:ends_at]
      return if ships_by.nil? || now <= ships_by

      waiting, last_reviewed_at = reviews_of_ships_sent
      [ ships_by, last_reviewed_at ].compact.max + grace_days.days unless waiting
    end

    # The ship deadline the computed end is counted from (config/shop_sale.yml), nil for none.
    def ships_by = settings[:ships_by]

    def grace_days = settings[:grace_days]

    def settings
      @settings ||= begin
        config = Rails.application.config_for(:shop_sale)
        times = %i[ends_at ships_by].to_h { |key| [ key, config[key].presence && Time.iso8601(config[key].to_s) ] }
        times.merge(grace_days: config[:grace_days].to_i)
      end
    end

    # [ is one still waiting, when the last was reviewed ] for the ships sent in by `ships_by`. on_sale? asks once per prize, so this is remembered
    # for the request, and in Rails.cache for a few minutes across requests.
    def reviews_of_ships_sent
      Memo.reviews ||= Rails.cache.fetch(cache_key, expires_in: CACHE_FOR) do
        sent = Ship.where(user_id: User.analytics_included.select(:id), status: Ship::DECISION_STATUSES, submitted_at: ..ships_by)
        waiting = sent.waiting.exists?
        [ waiting, (sent.maximum(:reviewed_at) unless waiting) ]
      end
    end

    def cache_key = "shop_sale/reviews/v1/#{ships_by.to_i}"

    # Forgets the settings and what was remembered about the ships.
    def reset!
      Rails.cache.delete(cache_key) if ships_by
      @settings = nil
      Memo.reset
    end

    # Whether a sale is showing now: its end is not known yet, or has not come.
    def live?(now = Time.current)
      finish = ends_at(now)
      finish.nil? || now < finish
    end

    # The price list in a file: [{ key:, from:, to:, options: [{ group:, option:, from:, to: }] }]. Raises Refused when the file is missing or is not
    # that shape.
    def read(path)
      raise Refused, "No price list at #{path}" unless path.present? && File.file?(path)

      items = YAML.safe_load_file(path)&.fetch("items", nil)
      raise Refused, "#{path} needs an `items:` list of { key:, from:, to: }" unless items.is_a?(Array) && items.all?(Hash)

      items.map { |row| { key: row["key"].to_s, from: row["from"], to: row["to"], options: read_options(path, row) } }
    rescue Psych::Exception => error
      raise Refused, "#{path} is not valid YAML (#{error.message.lines.first&.strip})"
    end

    def read_options(path, row)
      raw = row.fetch("options", {})
      shaped = raw.is_a?(Hash) && raw.values.all? { |choices| choices.is_a?(Hash) && choices.values.all?(Hash) }
      raise Refused, "#{path}: #{row['key']}: #{OPTIONS_SHAPE}" unless shaped

      raw.flat_map do |group, choices|
        choices.map { |option, prices| { group: group.to_s, option: option.to_s, from: prices["from"], to: prices["to"] } }
      end
    end

    # What starting the sale in `list` would do, from the rows as they are now. Writes nothing.
    def plan_start(list, items: current_items(list), options: current_options(items))
      problems = []
      seen = Set.new
      lines = list.filter_map do |row|
        key = row[:key]
        item = items[key]
        problem = start_problem(row, item, duplicate: !seen.add?(key))
        option_lines = item && !problem ? plan_options(row, item, options, problems) : []
        if problem
          problems << "#{key.presence || '(no key)'}: #{problem}"
          next
        end

        item_line(row, item, option_lines)
      end
      problems << "The list has no items" if list.empty?
      Plan.new(lines: lines, problems: problems)
    end

    # Starts the sale: checks again under row locks and changes every row, or none. Returns the Plan it carried out; raises Refused with the
    # problems when the list cannot be applied as a whole.
    def start!(list)
      ShopItem.transaction do
        items = current_items(list, lock: true)
        options = current_options(items, lock: true)
        plan = plan_start(list, items: items, options: options)
        raise Refused, plan.problems.join("\n") unless plan.ok?

        carry_out(plan, items, options, source: APPLY_SOURCE)
      end
    end

    # What ending every sale would do: each item and each choice on sale, back to its old price. Writes nothing.
    def plan_end(items: on_sale_items, options: on_sale_options(items))
      lines = items.values.map do |item|
        option_lines = options.values.select { |option| option.sale_item_key == item.key }.map do |option|
          OptionLine.new(group_key: option.sale_group_key, option_key: option.key, coins_delta: option.coins_delta, was_coins_delta: option.was_coins_delta,
                         new_coins_delta: option.was_coins_delta, new_was_coins_delta: nil, status: :change)
        end
        if item.was_coins
          Line.new(key: item.key, coins: item.coins, was_coins: item.was_coins, new_coins: item.was_coins, new_was_coins: nil, status: :change, options: option_lines)
        else
          Line.new(key: item.key, coins: item.coins, was_coins: nil, new_coins: item.coins, new_was_coins: nil, status: :unchanged, options: option_lines)
        end
      end
      Plan.new(lines: lines, problems: [])
    end

    # Ends every sale in one transaction. Returns the Plan it carried out (no lines when nothing was on sale).
    def end!
      ShopItem.transaction do
        items = on_sale_items(lock: true)
        options = on_sale_options(items, lock: true)
        carry_out(plan_end(items: items, options: options), items, options, source: END_SOURCE)
      end
    end

    # A line that lists only choices leaves the item's own price alone (it may be on sale or not).
    def options_only?(row) = row[:from].nil? && row[:to].nil? && row[:options].present?

    def start_problem(row, item, duplicate:)
      return "listed more than once" if duplicate
      return "not in the shop (no item has this key)" if item.nil?
      return "is the free signup item, which is never on sale" if item.coinless?
      return "is archived" unless item.active
      return if options_only?(row)
      return "`from` and `to` must be whole numbers of coins" unless row[:from].is_a?(Integer) && row[:to].is_a?(Integer)
      return "the sale price #{row[:to]} must be more than 0" unless row[:to].positive?
      return "the sale price #{row[:to]} is not below the price #{row[:from]}" unless row[:to] < row[:from]
      return if item.was_coins == row[:from] && item.coins == row[:to] # already on sale at these prices

      return "is already on sale (#{item.coins}, was #{item.was_coins}): end that sale first" if item.was_coins
      return "costs #{item.coins} now, not #{row[:from]}: the list is out of date" unless item.coins == row[:from]

      nil
    end

    def item_line(row, item, option_lines)
      if options_only?(row) || (item.was_coins == row[:from] && item.coins == row[:to])
        Line.new(key: item.key, coins: item.coins, was_coins: item.was_coins, new_coins: item.coins, new_was_coins: item.was_coins, status: :unchanged, options: option_lines)
      else
        Line.new(key: item.key, coins: item.coins, was_coins: item.was_coins, new_coins: row[:to], new_was_coins: item.coins, status: :change, options: option_lines)
      end
    end

    # The lines for an item's choices; each problem goes into `problems` as "key: group/option ...".
    def plan_options(row, item, options, problems)
      Array(row[:options]).filter_map do |wanted|
        option = options[[ item.key, wanted[:group], wanted[:option] ]]
        problem = option_problem(wanted, option)
        if problem
          problems << "#{item.key}: #{wanted[:group]}/#{wanted[:option]} #{problem}"
          next
        end

        if option.was_coins_delta == wanted[:from] && option.coins_delta == wanted[:to]
          OptionLine.new(group_key: wanted[:group], option_key: option.key, coins_delta: option.coins_delta, was_coins_delta: option.was_coins_delta,
                         new_coins_delta: option.coins_delta, new_was_coins_delta: option.was_coins_delta, status: :unchanged)
        else
          OptionLine.new(group_key: wanted[:group], option_key: option.key, coins_delta: option.coins_delta, was_coins_delta: option.was_coins_delta,
                         new_coins_delta: wanted[:to], new_was_coins_delta: option.coins_delta, status: :change)
        end
      end
    end

    def option_problem(wanted, option)
      return "is not one of the item's choices" if option.nil?
      return "is in an archived group" unless option.sale_group_active
      return "is archived" unless option.active
      return "`from` and `to` must be whole numbers of coins" unless wanted[:from].is_a?(Integer) && wanted[:to].is_a?(Integer)
      return "the sale surcharge #{wanted[:to]} can't be below 0" if wanted[:to].negative?
      return "the sale surcharge #{wanted[:to]} is not below the surcharge #{wanted[:from]}" unless wanted[:to] < wanted[:from]
      return if option.was_coins_delta == wanted[:from] && option.coins_delta == wanted[:to] # already on sale at these prices

      return "is already on sale (+#{option.coins_delta}, was +#{option.was_coins_delta}): end that sale first" if option.was_coins_delta
      return "adds #{option.coins_delta} now, not #{wanted[:from]}: the list is out of date" unless option.coins_delta == wanted[:from]

      nil
    end

    # `items` and `options` are the rows the plan was made from, locked: { key => ShopItem } and { [item, group, option keys] => ShopOption }.
    def carry_out(plan, items, options, source:)
      plan.lines.each do |line|
        item = items.fetch(line.key)
        if line.item_change?
          item.update!(coins: line.new_coins, was_coins: line.new_was_coins)
          AdminAudit.record_system!(action: "shop_item_updated", subject: item,
                                    metadata: { changed: "coins was_coins", coins_before: line.coins, coins_after: line.new_coins,
                                                was_coins_before: line.was_coins, was_coins_after: line.new_was_coins, source: source })
        end
        line.options.select(&:change?).each { |option_line| change_option(options.fetch([ item.key, option_line.group_key, option_line.option_key ]), item, option_line, source) }
      end
      plan
    end

    def change_option(option, item, line, source)
      option.update!(coins_delta: line.new_coins_delta, was_coins_delta: line.new_was_coins_delta)
      AdminAudit.record_system!(action: "shop_option_updated", subject: option,
                                metadata: { shop_item_key: item.key, group_key: line.group_key, option_key: line.option_key, changed: "coins_delta was_coins_delta",
                                            coins_before: line.coins_delta, coins_after: line.new_coins_delta, was_coins_delta_before: line.was_coins_delta,
                                            was_coins_delta_after: line.new_was_coins_delta, source: source })
    end

    # { key => ShopItem } for the keys in the list (no picture bytes). Locked FOR UPDATE inside start!.
    def current_items(list, lock: false)
      scope = ShopItem.without_content.where(key: list.map { |row| row[:key] }).order(:id)
      (lock ? scope.lock : scope).index_by(&:key)
    end

    # { [item key, group key, option key] => ShopOption } for every choice of these items (no picture bytes), each knowing its item's key and its
    # group's key and state. Locked FOR UPDATE (the options' rows only) inside start! and end!, after the items.
    def current_options(items, lock: false, scope: ShopOption.all)
      return {} if items.empty?

      scope = scope.without_content.joins(group: :shop_item).where(shop_items: { id: items.values.map(&:id) })
                   .select("shop_items.key AS sale_item_key, shop_option_groups.key AS sale_group_key, shop_option_groups.active AS sale_group_active")
                   .order("shop_options.id")
      scope = scope.lock("FOR UPDATE OF shop_options") if lock
      scope.index_by { |option| [ option.sale_item_key, option.sale_group_key, option.key ] }
    end

    # { key => ShopItem } for every item on sale, or with a choice on sale, in shop order. Locked FOR UPDATE inside end!.
    def on_sale_items(lock: false)
      with_sale_choice = ShopOptionGroup.where(id: ShopOption.where.not(was_coins_delta: nil).select(:shop_option_group_id)).select(:shop_item_id)
      scope = ShopItem.without_content.where.not(was_coins: nil).or(ShopItem.without_content.where(id: with_sale_choice)).in_order
      (lock ? scope.lock : scope).index_by(&:key)
    end

    # The choices on sale of these items, as current_options gives them.
    def on_sale_options(items, lock: false) = current_options(items, lock: lock, scope: ShopOption.where.not(was_coins_delta: nil))
  end
end
