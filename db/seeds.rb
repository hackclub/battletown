# This file should ensure the existence of records required to run the application in every environment (production,
# development, test). The code here should be idempotent so that it can be executed at any point in every environment.
# The data can then be loaded with the bin/rails db:seed command (or created alongside the database with db:setup).
#
# Example:
#
#   ["Action", "Comedy", "Drama", "Horror"].each do |genre_name|
#     MovieGenre.find_or_create_by!(name: genre_name)
#   end

# The boss chain's settings row, the default silly boss names (once: a name staff delete never comes back) and, when there is no boss yet, the
# first one through the same spawn as every other (idempotent; see Bosses::Seed). Pictures are uploaded at /admin/bosses/images; with none, bosses
# use the built-in art.
Bosses::Seed.call

# The default shop catalogue from config/prizes.yml (idempotent: adds missing items, never overwrites an edited one).
ShopItems::Seed.call
# The ship event's prize, a shop item of kind `event` (never bought, never listed): the migration adds it to a live database, this adds it to a fresh one. Staff
# change its name, description and picture at /admin/shop/event_sticker/edit. Never overwritten.
ShopItem.find_or_create_by!(key: "event_sticker") do |item|
  item.assign_attributes(name: "Limited edition Battletown sticker", description: "A limited edition sticker, earned during a Battletown event. One per person.",
                         coins: 0, tier: "shop", kind: "event", position: ShopItem.maximum(:position).to_i + 1)
end
if Rails.env.development?
  # A local copy shows the live prizes and their pictures (db/dev/live_shop_items.yml); once a database has them, `bin/rails dev:live_shop_items` refreshes them.
  ShopItems::LiveSnapshot.call unless ShopItem.exists?(key: ShopItems::LiveSnapshot.rows.first[:key])
  ShopItems::Seed.attach_placeholder_pictures
end
