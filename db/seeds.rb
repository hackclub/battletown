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
if Rails.env.development?
  # A local copy shows the live prizes and their pictures (db/dev/live_shop_items.yml); once a database has them, `bin/rails dev:live_shop_items` refreshes them.
  ShopItems::LiveSnapshot.call unless ShopItem.exists?(key: ShopItems::LiveSnapshot.rows.first[:key])
  ShopItems::Seed.attach_placeholder_pictures
end
