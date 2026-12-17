module ShopItems
  # Loads the default catalogue from config/prizes.yml into the shop_items table. That file is ONLY the default seed (and the
  # fallback while the table is missing or empty): once an item is in the table, staff own it at /admin/shop.
  #
  # Idempotent and never destructive: an item whose key already exists is left exactly as it is (an edited price, name or
  # picture is never overwritten, an archived item stays archived), and only missing keys are added. Run by the migration that
  # creates the table, by `db:seed` and by `bin/rails shop_items:import`.
  #
  # Order: the paid items by price then name (the order the shop has always shown), then the free sticker, then event prizes. Positions run 1..n.
  module Seed
    module_function

    # The attribute hashes for every item in the YAML, ready for ShopItem. `image` in the YAML is ignored: pictures are
    # uploaded in the admin (and stored in the database), not named in a file.
    def rows
      entries = Rails.application.config_for(:prizes).fetch(:prizes).map(&:to_h)
      free, rest = entries.partition { |entry| entry[:free_signup] }
      event, paid = rest.partition { |entry| entry[:event] }
      (paid.sort_by { |entry| [ entry[:coins], entry[:name] ] } + free + event).each_with_index.map do |entry, index|
        { key: entry.fetch(:key), name: entry.fetch(:name), description: entry[:description].to_s, emoji: entry[:emoji],
          coins: entry.fetch(:coins), tier: entry.fetch(:tier, "shop"), kind: entry[:free_signup] ? "free_signup" : (entry[:event] ? "event" : "regular"),
          position: index + 1, active: true, requires_shipping: entry.fetch(:requires_shipping, true) }
      end
    end

    # Development only (db/seeds.rb): gives each item that has no picture the placeholder photo config/prizes.yml names, so a fresh
    # local database shows pictures on the dashboard, the quiz and the shop like the live one. Never replaces a picture; returns how many it set.
    def attach_placeholder_pictures
      count = 0
      Rails.application.config_for(:prizes).fetch(:prizes).map(&:to_h).each do |entry|
        path = Rails.root.join("app/assets/images", entry[:image].to_s)
        item = entry[:image].present? && File.file?(path) ? ShopItem.find_by(key: entry.fetch(:key)) : nil
        next if item.nil? || item.image?

        item.attach_image(ShipImages::Processor.call(path.to_s, config: ShopItems::Config.current))
        item.save!
        count += 1
      end
      Prize.reload!
      count
    end

    # Adds the missing items and returns how many it added.
    def call
      ShopItem.reset_column_information
      existing = ShopItem.pluck(:key)
      offset = ShopItem.maximum(:position).to_i
      missing = rows.reject { |row| existing.include?(row[:key]) }
      missing = missing.reject { |row| row[:kind] == "free_signup" } if ShopItem.exists?(kind: "free_signup")
      return 0 if missing.empty?

      # Only the columns this table has: the migration that creates the table runs before later ones add `requires_shipping`
      # (a database upgrading step by step), and those columns then take their own defaults.
      columns = ShopItem.column_names.map(&:to_sym)
      missing = missing.map { |row| row.slice(*columns) }
      missing.each do |row|
        item = ShopItem.new(row.merge(position: row[:position] + offset))
        raise ArgumentError, "config/prizes.yml: #{row[:key]}: #{item.errors.full_messages.to_sentence}" unless item.valid?
      end
      ShopItem.insert_all(missing.map { |row| row.merge(position: row[:position] + offset) }, unique_by: :key).length.tap { Prize.reload! }
    end
  end
end
