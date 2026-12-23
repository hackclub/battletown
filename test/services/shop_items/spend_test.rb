require "test_helper"
require_relative "../../support/shop_helper"
require_relative "../../support/ships_test_support"

# What the shop actually costs per approved hour (ShopItems::Spend): standing orders' copied costs over approved hours.
class ShopItems::SpendTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShipsTestSupport

  def order(user, cents:, region:, coins: 100, status: "requested", estimated: false, kind: "purchase")
    Order.create!(user: user, prize_key: "tshirt", prize_name: "T-shirt", coins: kind == "purchase" ? coins : 0, kind: kind, status: status,
                  idempotency_key: SecureRandom.hex(8), cost_cents: cents, cost_region: region, cost_estimated: estimated,
                  cancelled_at: (Time.current if status == "cancelled"))
  end

  setup do
    @user = users(:onboarded)
    Ship.where(user: @user).delete_all
  end

  test "nothing yet: no hours, no orders, no rate" do
    spend = ShopItems::Spend.call
    assert_nil spend.cents_per_hour
    assert_nil spend.held_cents
  end

  test "the cost of standing orders over approved hours, with cancelled orders and uncosted ones left out" do
    order(@user, cents: 8000, region: "US")
    order(@user, cents: 4000, region: "IN", estimated: true)
    order(@user, cents: 9999, region: "US", status: "cancelled")
    order(@user, cents: nil, region: nil)
    (2..4).each { |back| code(@user, Date.current - back, 10 * 3600) }
    submit_ship(make_project(@user)).update_columns(status: "approved", approved_seconds: 30 * 3600, reviewed_at: Time.current)
    spend = ShopItems::Spend.call

    assert_equal [ 2, 12_000, 1, 1 ], [ spend.orders, spend.cents, spend.uncosted, spend.estimated ]
    assert_equal [ [ "US", 1, 8000 ], [ "IN", 1, 4000 ] ], spend.regions.map { |row| [ row.region, row.orders, row.cents ] }
    assert_equal 400, spend.cents_per_hour, "$120 over 30 hours"
  end

  test "an order counts at what was paid once staff enter it, and paid is set against expected" do
    first = order(@user, cents: 8000, region: "US")
    order(@user, cents: 4000, region: "IN")
    first.update_columns(paid_cents: 8800)
    spend = ShopItems::Spend.call
    assert_equal 12_800, spend.cents
    assert_equal [ 1, 8800, 8000 ], [ spend.paid_orders, spend.paid_cents, spend.expected_for_paid_cents ]
  end

  test "coins held are valued at what a coin has cost in purchases" do
    order(@user, cents: 8000, region: "US", coins: 200) # 40 cents a coin
    give_coins(@user, 50)
    spend = ShopItems::Spend.call
    assert_equal Rational(40), spend.cents_per_coin
    assert_equal 50 * 40, spend.held_cents
  end
end
