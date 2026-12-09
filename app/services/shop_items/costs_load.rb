# Loads what shop items cost Hack Club from a file in config/shop_costs/ (`bin/rails shop:costs:load`): per item, its cost per region in US dollars
# with where it was priced, the countries it can't be sent to (`blocked`), the optional "only sent to" list (`ships_to`) and whether it is a
# higher-value item; and items to add that do not exist yet.
#
#   items:
#     aula_f75: { blocked: [ BR ], costs: { US: 79.99, UK: 84.99 }, store: "aulagear.com" }
#   new_items:
#     xp_pen_deco_fun_s: { name: "...", description: "...", emoji: "✏️", ships_to: [ IN ], costs: { IN: 32.31 }, store: "..." }
#
# For each item listed, its cost rows become exactly the regions listed (a region not listed loses its row), `blocked_countries` and `ships_to`
# become the lists given (none given: no list) and `higher_value` the flag (false when not given). A new item is added at the end of the shop at its suggested
# price (ShopItems::Costs), in the shop at once. Prices of existing items are never touched here: that is the sale's list (ShopItems::Sale).
#
# All or nothing: every line is checked first and one problem refuses the whole file, then everything changes in one transaction, with one
# audit row per item changed (AdminAudit.record_system!, `source: shop:costs:load`). Loading the same file twice changes nothing the second time.
module ShopItems
  module CostsLoad
    Line = Data.define(:key, :status, :regions, :ships_to_changed, :blocked_changed, :higher_value_changed, :blend_cents, :suggested_coins, :coins) do
      def change? = status != :unchanged
    end

    Plan = Data.define(:lines, :problems) do
      def ok? = problems.empty?
    end

    Refused = Class.new(StandardError)

    SOURCE = "shop:costs:load".freeze

    module_function

    # The file as { "items" => { key => entry }, "new_items" => { key => entry } }. Raises Refused when it is missing or not that shape.
    def read(path)
      raise Refused, "No cost file at #{path}" unless path.present? && File.file?(path)

      data = YAML.safe_load_file(path)
      raise Refused, "#{path} needs an `items:` map of item keys" unless data.is_a?(Hash) && data["items"].is_a?(Hash)

      { "items" => data["items"], "new_items" => data["new_items"] || {} }
    rescue Psych::Exception => error
      raise Refused, "#{path} is not valid YAML (#{error.message.lines.first&.strip})"
    end

    # What loading `data` would do, from the rows as they are now. Writes nothing.
    def plan(data, items: current_items(data))
      problems = []
      lines = entries(data).filter_map do |key, entry, new_item|
        item = items[key]
        problem = problem_for(key, entry, item, new_item)
        if problem
          problems << "#{key}: #{problem}"
          next
        end

        line_for(key, entry, item)
      end
      problems << "The file lists no items" if lines.empty? && problems.empty?
      Plan.new(lines: lines, problems: problems)
    end

    # Loads it: checks again under row locks and changes everything, or nothing. Returns the Plan carried out; raises Refused with the problems.
    def load!(data)
      ShopItem.transaction do
        items = current_items(data, lock: true)
        plan = plan(data, items: items)
        raise Refused, plan.problems.join("\n") unless plan.ok?

        plan.lines.select(&:change?).each { |line| carry_out(line, entry_for(data, line.key), items[line.key]) }
        plan
      end
    end

    # [key, entry, new_item?] for every item in the file, existing items first.
    def entries(data)
      data["items"].map { |key, entry| [ key.to_s, entry, false ] } + data["new_items"].map { |key, entry| [ key.to_s, entry, true ] }
    end

    def entry_for(data, key) = data["items"][key] || data["new_items"][key]

    def problem_for(key, entry, item, new_item)
      return "is not a map of ships_to, costs and store" unless entry.is_a?(Hash)
      return "not in the shop (no item has this key)" if item.nil? && !new_item
      return "is the free signup item, which has no costs here" if item&.free_signup?
      return "needs a name to be added" if item.nil? && entry["name"].to_s.strip.empty?
      return "has no costs" unless entry["costs"].is_a?(Hash) && entry["costs"].any?

      regions = Costs::Config.current.regions
      unknown = entry["costs"].keys.map(&:to_s) - regions
      return "has costs for regions that don't exist: #{unknown.join(', ')}" if unknown.any?
      bad = entry["costs"].reject { |_, dollars| cents(dollars) }
      return "has costs that are not dollar amounts: #{bad.keys.join(', ')}" if bad.any?
      %w[blocked ships_to].each do |field|
        return "#{field} must be a list of country codes" unless entry[field].nil? || entry[field].is_a?(Array)

        wrong = Array(entry[field]).map(&:to_s).reject { |code| code.match?(/\A[A-Z]{2}\z/) && TZInfo::Country.all_codes.include?(code) }
        return "#{field} has codes that are not countries: #{wrong.join(', ')}" if wrong.any?
      end
      nil
    end

    def line_for(key, entry, item)
      wanted = wanted_costs(entry)
      had = item ? item.costs.to_h { |cost| [ cost.region, [ cost.cost_cents, cost.store ] ] } : {}
      regions = (wanted.keys | had.keys).select { |region| wanted[region] != had[region] }.sort_by { |region| Costs::Config.current.regions.index(region) }
      ships_to = wanted_list(entry, "ships_to")
      blocked = wanted_list(entry, "blocked")
      higher = entry["higher_value"] == true
      ships_changed = item ? item.ships_to != ships_to : !ships_to.nil? # for a new item: whether it gets a list at all
      blocked_changed = item ? item.blocked_countries != blocked : !blocked.nil?
      higher_changed = item ? item.higher_value != higher : higher
      preview = ShopItem.new(higher_value: higher)
      rows = wanted.map { |region, (cost_cents, _)| ShopItemCost.new(region: region, cost_cents: cost_cents) }
      blend = Costs.blend(preview, costs: rows)
      status = if item.nil? then :create
      elsif regions.any? || ships_changed || blocked_changed || higher_changed then :update
      else :unchanged
      end
      Line.new(key: key, status: status, regions: regions, ships_to_changed: ships_changed, blocked_changed: blocked_changed, higher_value_changed: higher_changed,
               blend_cents: blend&.cents, suggested_coins: Costs.suggested_coins(preview, blend: blend), coins: item&.coins)
    end

    def carry_out(line, entry, item)
      if item.nil?
        item = ShopItem.create!(key: line.key, kind: "regular", tier: "shop", name: entry["name"].to_s.strip, description: entry["description"].to_s.strip,
                                emoji: entry["emoji"].presence, coins: line.suggested_coins, active: true, requires_shipping: true,
                                position: ShopItem.maximum(:position).to_i + 1)
        AdminAudit.record_system!(action: "shop_item_created", subject: item, metadata: { coins: item.coins, kind: item.kind, active: true, picture: false, source: SOURCE })
      end
      before = Costs.blend(item)
      wanted = wanted_costs(entry)
      ShopItemCost.where(shop_item_id: item.id).where.not(region: wanted.keys).delete_all
      wanted.each do |region, (cost_cents, store)|
        ShopItemCost.find_or_initialize_by(shop_item_id: item.id, region: region).update!(cost_cents: cost_cents, store: store)
      end
      item.update!(ships_to: wanted_list(entry, "ships_to"), blocked_countries: wanted_list(entry, "blocked"), higher_value: entry["higher_value"] == true)
      AdminAudit.record_system!(action: "shop_item_costs_updated", subject: item,
                                metadata: { regions: line.regions.join(" "), blend_before_cents: before&.cents, blend_after_cents: line.blend_cents,
                                            ships_to_changed: line.ships_to_changed, blocked_changed: line.blocked_changed, higher_value: item.higher_value,
                                            source: SOURCE })
    end

    # { region => [cents, store] } from an entry.
    def wanted_costs(entry)
      store = entry["store"].to_s.squish.first(ShopItemCost::STORE_MAX)
      entry["costs"].to_h { |region, dollars| [ region.to_s, [ cents(dollars), store ] ] }
    end

    # A country list from the entry (`ships_to` or `blocked`), sorted, or nil when it gives none.
    def wanted_list(entry, field) = entry[field].presence && Array(entry[field]).map(&:to_s).uniq.sort

    # 84.99 (a YAML number) or "84.99" to 8499; nil for anything else. Through the decimal text, so 84.99 never becomes 8498.
    def cents(dollars)
      text = dollars.is_a?(Float) ? format("%.2f", dollars) : dollars.to_s
      return unless text.match?(/\A\d{1,5}(\.\d{1,2})?\z/)

      value = (BigDecimal(text) * 100).to_i
      value if value.between?(1, ShopItemCost::CENTS_MAX)
    end

    # { key => ShopItem } for the keys in the file (no picture bytes). Locked FOR UPDATE inside load!.
    def current_items(data, lock: false)
      scope = ShopItem.without_content.where(key: entries(data).map(&:first)).order(:id)
      (lock ? scope.lock : scope).index_by(&:key)
    end
  end
end
