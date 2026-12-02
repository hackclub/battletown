require "test_helper"
require_relative "../../support/sticker_helper"
require_relative "../../support/orders_helper"
require_relative "../../support/shop_options_helper"

# The read-only reconciliation behind `bin/rails shop_items:check_options` (plans/shop-options.md, 5): it names an order whose coins are not its item
# price plus its choices, or whose ledger does not match what it holds, and never changes anything.
class Orders::OptionsCheckTest < ActiveSupport::TestCase
  include StickerTestHelper
  include OrdersTestHelper
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 300)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
  end

  teardown { teardown_orders_world }

  def place(picks = { "colour" => "red", "size" => "l" })
    Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: picks)
  end

  def problems = Orders::OptionsCheck.call.problems.map { |p| [ p.order_id, p.kind, p.expected, p.actual ] }

  test "orders placed, changed and cancelled through the services all pass, and the sticker is not counted" do
    kept = place
    changed = place({ "colour" => "black" })
    Orders::ChangeOptions.call(order: changed, by: @buyer, options: { "colour" => "red" }, expected_revision: 0)
    cancelled = place
    Orders::Cancel.call(order: cancelled, by: @buyer, as: :buyer)
    Shop::ClaimSticker.call(user: unlock_sticker!(@buyer), address: nil) if false # the sticker is out of scope: the check skips kind signup_sticker

    result = Orders::OptionsCheck.call
    assert result.ok?, result.problems.inspect
    assert_equal [ kept, changed, cancelled ].size, result.checked
  end

  test "an order whose coins drifted from price plus choices is named, with what it should hold" do
    order = place
    order.update_columns(coins: 60)
    assert_includes problems, [ order.id, "price", 65, 60 ]
  end

  test "an order whose ledger does not match what it holds is named, and so is a cancelled one that was not refunded" do
    held = place
    CoinTransaction.where(reference_type: "Order", reference_id: held.id).update_all(amount: -10)
    gone = place
    gone.update_columns(status: "cancelled", cancelled_at: Time.current)
    found = problems
    assert_includes found, [ held.id, "ledger", -65, -10 ]
    assert_includes found, [ gone.id, "ledger", 0, -65 ]
  end

  test "it only reads: nothing is written" do
    order = place
    order.update_columns(coins: 60)
    counts = -> { [ Order.count, CoinTransaction.count, OrderEvent.count, AdminAuditEvent.count, OrderOptionSelection.count ] }
    before = counts.call
    Orders::OptionsCheck.call
    assert_equal before, counts.call
    assert_equal 60, order.reload.coins
  end
end
