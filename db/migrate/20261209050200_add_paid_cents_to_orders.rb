# What Hack Club actually paid for an order, in US cents, entered by staff on the order page once they have bought it (the card charge:
# item, tax and shipping). 0 is allowed (a free replacement). NULL until someone enters it. Staff only; compared with `cost_cents`, the
# expected cost copied when the order was placed.
#
# Expand-only: one nullable column. Old pods ignore it.
class AddPaidCentsToOrders < ActiveRecord::Migration[8.1]
  def change
    add_column :orders, :paid_cents, :integer
    add_check_constraint :orders, "paid_cents IS NULL OR paid_cents BETWEEN 0 AND 1000000", name: "orders_paid_cents_check"
  end
end
