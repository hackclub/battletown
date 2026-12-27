# Where a posted shop item can't be sent: `blocked_countries`, the countries no allowed store delivers it to (ISO 3166-1 alpha-2). Everywhere
# else is allowed, because checking every country is not feasible (the owner, 2026-12-09). `ships_to` stays, as the optional "only sent to" list
# for an item meant for some countries alone (the XP-Pen tablet, India only). Both NULL (or empty): sent anywhere.
#
# Expand-only: one nullable column. Old pods ignore it (they read `ships_to`, which nothing sets for an ordinary item from now on).
class AddBlockedCountriesToShopItems < ActiveRecord::Migration[8.1]
  def change
    add_column :shop_items, :blocked_countries, :string, array: true
    add_check_constraint :shop_items, "blocked_countries IS NULL OR array_to_string(blocked_countries, ',') ~ '^([A-Z]{2}(,[A-Z]{2})*)?$'",
                         name: "shop_items_blocked_countries_check"
  end
end
