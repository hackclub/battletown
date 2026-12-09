# A sale: the item's price before it went on sale, shown struck through next to `coins` (the price people pay). NULL when the item is not on
# sale. It is only ever shown: orders, charges and refunds read `coins` alone. The database keeps it honest: higher than the price it replaces,
# and never on the free signup item. The table has a handful of rows and every row starts NULL, so the constraint is added and checked at once.
class AddWasCoinsToShopItems < ActiveRecord::Migration[8.1]
  def change
    add_column :shop_items, :was_coins, :integer
    add_check_constraint :shop_items, "was_coins IS NULL OR (kind = 'regular' AND was_coins > coins)", name: "shop_items_was_coins_check"
  end
end
