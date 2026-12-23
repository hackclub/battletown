require "test_helper"
require_relative "../../support/shop_helper"
require_relative "../../support/shop_options_helper"

# An order copies what it is expected to cost Hack Club for the region it ships to (Orders::CostSnapshot), when it is placed and when
# the buyer changes the address while it waits. Staff only: nothing here is ever shown to the buyer.
class Orders::CostSnapshotTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    @user = eligible!(users(:onboarded))
    give_coins(@user, 5000)
    @item = ShopItem.find_by!(key: "tshirt")
    { "US" => 2000, "IN" => 3000, "EU" => 2500 }.each { |region, cents| ShopItemCost.create!(shop_item: @item, region: region, cost_cents: cents) }
  end

  def place(country: "US", key: SecureRandom.hex(8), options: {})
    offer_addresses!(@user, key, [ hca_address("addr_one", primary: true, country: country) ])
    Orders::Place.call(user: @user, prize_key: "tshirt", idempotency_key: key, address_id: "addr_one", address_required: true, options: options)
  end

  # Colour (Black +0, Red +5) and Size (S, M, L +10) on the tshirt, with what each choice adds to the cost.
  def options_with_costs!(red: 1500, large: 400)
    shop = make_options_shop!
    shop.red.update!(extra_cost_cents: red)
    shop.large.update!(extra_cost_cents: large)
    Flipper.enable(:shop_options)
    shop
  end

  test "an order shipping to a region with a cost copies that cost, exactly" do
    order = place(country: "IN")
    assert_equal [ 3000, "IN", false ], [ order.cost_cents, order.cost_region, order.cost_estimated ]
    assert_equal [ 2500, "EU" ], place(country: "DE").then { |again| [ again.cost_cents, again.cost_region ] }
  end

  test "a region with no cost uses the item's blended cost and says it is estimated" do
    order = place(country: "BR") # ROW: no cost
    blend = ShopItems::Costs.blend(@item).cents # US 14, IN 25, EU 10
    assert_equal (2000 * 14 + 3000 * 25 + 2500 * 10 + 24) / 49, blend
    assert_equal [ blend, "ROW", true ], [ order.cost_cents, order.cost_region, order.cost_estimated ]
  end

  test "an item that costs the same everywhere is exact even with no address" do
    gift = ShopItem.create!(key: "gift_card", name: "Gift card", coins: 100, tier: "shop", kind: "regular", requires_shipping: false)
    %w[US IN ROW].each { |region| ShopItemCost.create!(shop_item: gift, region: region, cost_cents: 2500) }
    order = Orders::Place.call(user: @user, prize_key: "gift_card", idempotency_key: "gift")
    assert_equal [ 2500, nil, false ], [ order.cost_cents, order.cost_region, order.cost_estimated ]
  end

  test "an item with no costs leaves the order's cost empty, and the database keeps the three together" do
    ShopItemCost.where(shop_item: @item).delete_all
    order = place
    assert_equal [ nil, nil, false ], [ order.cost_cents, order.cost_region, order.cost_estimated ]
    assert_raises(ActiveRecord::StatementInvalid) { order.update_columns(cost_region: "US") }
  end

  test "a repeat of the same order never copies again, and changing the item's costs later never touches the order" do
    order = place(key: "same")
    ShopItemCost.find_by!(shop_item: @item, region: "US").update!(cost_cents: 9999)
    again = Orders::Place.call(user: @user, prize_key: "tshirt", idempotency_key: "same", address_id: "addr_one", address_required: true)
    assert_equal order.id, again.id
    assert_equal 2000, order.reload.cost_cents
  end

  test "the buyer changing the address to another country moves the cost to that region" do
    order = place(country: "US")
    offer_addresses!(@user, "order-#{order.id}", [ hca_address("addr_in", country: "IN") ])
    Orders::AttachAddress.replace!(order: order, by: @user, address_id: "addr_in")
    assert_equal [ 3000, "IN" ], [ order.reload.cost_cents, order.cost_region ]
  end

  test "an order's choices add their extra cost, the same in every region, to its own region's cost and to the blend" do
    options_with_costs!
    assert_equal [ 2000 + 1500 + 400, "US", false ], place(options: { "colour" => "red", "size" => "l" }).then { |order| [ order.cost_cents, order.cost_region, order.cost_estimated ] }
    assert_equal 3000 + 1500, place(country: "IN", options: { "colour" => "red", "size" => "s" }).cost_cents
    blend = ShopItems::Costs.blend(@item).cents
    assert_equal [ blend + 400, "ROW", true ], place(country: "BR", options: { "colour" => "black", "size" => "l" }).then { |order| [ order.cost_cents, order.cost_region, order.cost_estimated ] }
    assert_equal 2000, place(options: { "colour" => "black" }).cost_cents, "a choice with no extra cost adds nothing"
  end

  test "an item with no costs stays uncosted whatever its choices add, and a total past the order's limit is capped instead of refusing the purchase" do
    options_with_costs!(red: ShopOption::EXTRA_COST_CENTS_MAX)
    assert_equal ShopItemCost::CENTS_MAX, place(options: { "colour" => "red" }).cost_cents
    ShopItemCost.where(shop_item: @item).delete_all
    assert_equal [ nil, nil, false ], place(options: { "colour" => "red", "size" => "l" }).then { |order| [ order.cost_cents, order.cost_region, order.cost_estimated ] }
  end

  test "changing an order's choices re-costs it with the choices it holds now, and later cost edits never touch it" do
    shop = options_with_costs!
    order = place(options: { "colour" => "black" })
    assert_equal 2000, order.cost_cents
    Orders::ChangeOptions.call(order: order, by: @user, options: { "colour" => "red" }, expected_revision: 0)
    assert_equal [ 3500, "US" ], [ order.reload.cost_cents, order.cost_region ]
    Orders::ChangeOptions.call(order: order, by: @user, options: { "size" => "l" }, expected_revision: 1)
    assert_equal 3900, order.reload.cost_cents, "the colour it kept still counts"
    shop.red.update!(extra_cost_cents: 9999)
    assert_equal 3900, order.reload.cost_cents
  end
end
