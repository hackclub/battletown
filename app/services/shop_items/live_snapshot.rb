module ShopItems
  # Development only: makes the local Armoury the live one. Loads db/dev/live_shop_items.yml (a snapshot of the real prizes: names, descriptions,
  # coins, delivery, and their pictures in db/dev/live_shop_pictures/) into the shop_items table, in the live order. Items already there that are not in the
  # snapshot (the placeholder prizes from config/prizes.yml) are archived, never deleted; the free signup sticker is left as it is. Safe to run again:
  # an item that is in the snapshot is set back to the snapshot's values, its sale too (`was_coins`, absent = not on sale, so a local sale from
  # `shop:sale:apply` is cleared). `bin/rails dev:live_shop_items` runs it; so does db:seed on a database with no shop items yet.
  #
  # The snapshot is from before the December merge and knows nothing of choices: both SUPERLIGHT mice are in it, so running it again brings the
  # white one back. To merge them as production did, load the costs (`shop:costs:load FILE=config/shop_costs/2026-12-08.yml APPLY=1`), turn the
  # `shop_options` flag on, then `shop:items:variants FILE=config/shop_variants/2026-12.yml APPLY=1` (ShopItems::Variants; safe to run again).
  module LiveSnapshot
    DIRECTORY = Rails.root.join("db/dev")

    module_function

    def rows = YAML.load_file(DIRECTORY.join("live_shop_items.yml")).fetch("items").map(&:symbolize_keys)

    # Returns how many items the snapshot set.
    def call
      wanted = rows
      ShopItem.where(kind: "regular").where.not(key: wanted.map { |row| row[:key] }).update_all(active: false)
      wanted.each_with_index do |row, index|
        item = ShopItem.find_or_initialize_by(key: row[:key])
        item.kind = "regular" if item.new_record?
        item.assign_attributes(name: row[:name], description: row[:description], coins: row[:coins], was_coins: row[:was_coins], tier: "shop",
                               requires_shipping: row[:requires_shipping], active: true, position: index + 1)
        picture = DIRECTORY.join("live_shop_pictures", row[:image].to_s)
        item.attach_image(ShipImages::Processor.call(picture.to_s, config: ShopItems::Config.current)) if picture.file?
        item.save!
      end
      ShopItem.where(kind: "free_signup").update_all(position: wanted.size + 1)
      Prize.reload!
      wanted.size
    end
  end
end
