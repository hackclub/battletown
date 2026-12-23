# What an order is expected to cost Hack Club, copied from the item's costs (ShopItems::Costs) when it is placed and again when the buyer
# changes its address while it waits: `cost_cents` (US cents) for `cost_region`, the region of the shipping address. `cost_estimated` is
# true when that region had no cost and the item's blended cost was used instead. All NULL when the item had no costs then. Staff only.
#
# Expand-only: three nullable columns (cost_estimated has a default). Old pods ignore them.
class AddCostToOrders < ActiveRecord::Migration[8.1]
  def change
    add_column :orders, :cost_cents, :integer
    add_column :orders, :cost_region, :string, limit: 3
    add_column :orders, :cost_estimated, :boolean, null: false, default: false
    add_check_constraint :orders, "cost_cents IS NULL OR cost_cents BETWEEN 1 AND 1000000", name: "orders_cost_cents_check"
    add_check_constraint :orders, "cost_region IS NULL OR cost_region IN ('US', 'CA', 'UK', 'EU', 'AU', 'IN', 'ROW')", name: "orders_cost_region_check"
    add_check_constraint :orders, "cost_cents IS NOT NULL OR (cost_region IS NULL AND NOT cost_estimated)", name: "orders_cost_pair_check"
  end
end
