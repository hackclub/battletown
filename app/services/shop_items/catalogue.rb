module ShopItems
  # Where `Prize` gets its items: the shop_items table, read once per request (or job) and remembered in
  # ActiveSupport::CurrentAttributes, which Rails clears at the start and end of every request and job. So a page that asks for
  # the catalogue ten times runs one query, a new request always sees what staff last saved, and a change made in this very
  # request (ShopItem after_commit) is visible straight away. No picture bytes are ever loaded here.
  #
  # A change bumps a process-wide generation number that the remembered copy is stamped with, so a copy made before a change is
  # never used after it, however the request state is scoped (the Rails executor, a test, a console). Other server processes
  # simply start their next request from the table.
  #
  # Option groups (colour, size: plans/shop-options.md) are read the same way but only when something asks, once per request, so the landing
  # page and the onboarding picker never pay for them (a player's goal does: User#goal counts its choices). They are for RENDERING; whatever
  # decides a price or a choice reads fresh rows.
  # While the `shop_options` flag is off nothing is read and every item has none.
  #
  # Falls back to config/prizes.yml (ShopItems::Seed.rows) when the table does not exist yet or has no rows, so boot,
  # `assets:precompile`, `db:prepare` and a fresh database nobody has seeded still have a catalogue.
  module Catalogue
    class Store < ActiveSupport::CurrentAttributes
      attribute :items, :generation, :option_groups, :option_groups_generation
    end

    GENERATION = Concurrent::AtomicFixnum.new
    EMPTY = [].freeze

    module_function

    def items
      if Store.items.nil? || Store.generation != GENERATION.value
        Store.generation = GENERATION.value
        Store.items = load_items.freeze
      end
      Store.items
    end

    # The frozen PrizeOptionGroups of one item, in staff order (all of them, archived too); [] for an unknown item or while the flag is off.
    def option_groups_for(item_key)
      return EMPTY unless Features.enabled?(:shop_options)

      if Store.option_groups.nil? || Store.option_groups_generation != GENERATION.value
        Store.option_groups_generation = GENERATION.value
        Store.option_groups = load_option_groups.freeze
      end
      Store.option_groups.fetch(item_key.to_s, EMPTY)
    end

    def reset
      GENERATION.increment
      Store.reset
    end

    def load_items
      rows = table_rows
      rows.empty? ? Seed.rows.map { |attributes| from_attributes(attributes) } : rows.map { |item| from_item(item) }
    end

    # nil-safe: a database that is down or has no such table gives no rows (so the YAML is used), never an error.
    def table_rows
      return [] unless ShopItem.table_exists?

      ShopItem.without_content.in_order.to_a
    rescue ActiveRecord::NoDatabaseError, ActiveRecord::ConnectionNotEstablished, ActiveRecord::DatabaseConnectionError
      []
    end

    # { item key => [PrizeOptionGroup] }: two queries (groups with their item's key, then their options, without their picture bytes).
    def load_option_groups
      return {} unless ShopOptionGroup.table_exists? && ShopOption.table_exists?

      groups = ShopOptionGroup.joins(:shop_item).select("shop_option_groups.*, shop_items.key AS item_key").includes(:options).in_order
      groups.group_by(&:item_key).transform_values { |rows| rows.map { |group| prize_group(group) }.freeze }
    rescue ActiveRecord::NoDatabaseError, ActiveRecord::ConnectionNotEstablished, ActiveRecord::DatabaseConnectionError
      {}
    end

    def prize_group(group)
      options = group.options.map do |option|
        PrizeOption.new(id: option.id, key: option.key, label: option.label, coins_delta: option.coins_delta, active: option.active, position: option.position,
                        image: ShopOption.image_path_for(group.item_key, group.key, option.key, option.image_sha256),
                        cutout_image: ShopOption.image_path_for(group.item_key, group.key, option.key, option.image_sha256, cutout: true),
                        was_coins_delta: option.was_coins_delta)
      end
      PrizeOptionGroup.new(id: group.id, key: group.key, label: group.label, required: group.required, active: group.active, position: group.position,
                           options: options.freeze)
    end

    def from_item(item)
      Prize.new(key: item.key, name: item.name, description: item.description, coins: item.coins, emoji: item.emoji,
                image: item.image_path, cutout_image: item.cutout_image_path, tier: item.tier, free_signup: item.free_signup?, kind: item.kind, active: item.active, position: item.position,
                requires_shipping: item.requires_shipping, ships_to: item.ships_to&.freeze, was_coins: item.was_coins,
                blocked_countries: item.blocked_countries&.freeze)
    end

    def from_attributes(attributes)
      Prize.new(key: attributes[:key], name: attributes[:name], description: attributes[:description], coins: attributes[:coins],
                emoji: attributes[:emoji], image: nil, tier: attributes[:tier], free_signup: attributes[:kind] == "free_signup", kind: attributes.fetch(:kind, "regular"),
                active: true, position: attributes[:position], requires_shipping: attributes.fetch(:requires_shipping, true))
    end
  end
end
