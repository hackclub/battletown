# Two staff-set numbers on each shop option (plans/shop-options.md, the owner's 2026-12-09 decisions):
#
# - extra_cost_cents: what picking this choice adds to the item's cost to Hack Club, in US cents, the same in every region (the $50 Steam card
#   costs $25 more than the $25 one wherever it ships). Orders::CostSnapshot adds the extras of an order's current choices to the item's own cost.
#   0 means none. Staff only: never shown to a player.
# - was_coins_delta: the choice's surcharge before a sale, shown struck through next to `coins_delta` (the surcharge people pay), like
#   shop_items.was_coins for the item's own price. NULL when the choice is not on sale. It is only ever shown: orders copy `coins_delta`.
#   Higher than the surcharge it replaces and at most ShopItem::COINS_MAX, which the database checks too.
#
# Expand-only: one column with a safe default and one nullable column. Old pods ignore both. The table has a handful of rows and every row
# starts at the default, so the constraints are added and checked at once.
class AddExtraCostAndWasCoinsDeltaToShopOptions < ActiveRecord::Migration[8.1]
  def change
    add_column :shop_options, :extra_cost_cents, :integer, null: false, default: 0
    add_check_constraint :shop_options, "extra_cost_cents BETWEEN 0 AND 1000000", name: "shop_options_extra_cost_cents_check"
    add_column :shop_options, :was_coins_delta, :integer
    add_check_constraint :shop_options, "was_coins_delta IS NULL OR (was_coins_delta > coins_delta AND was_coins_delta <= 1000000)",
                         name: "shop_options_was_coins_delta_check"
  end
end
