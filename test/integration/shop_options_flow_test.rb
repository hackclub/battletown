require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# The whole life of an order with choices, through the real pages and the real services (plans/shop-options.md, 10.5): buy with choices, change
# them down and up (buyer, then staff), cancel, and see the coin ledger come out at zero with `orders.coins` equal to the item price plus the
# choices at every step. "tshirt" costs 50: Colour Black +0 / Red +5, Size S +0 / M +0 / L +10. The detail of each step lives in the
# narrower tests; this one proves they fit together.
class ShopOptionsFlowTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include AdminSignIn
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 300)
    @buyer.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
  end

  teardown { teardown_orders_world }

  def ledger_for(order) = CoinTransaction.where(reference_type: "Order", reference_id: order.id)

  def balance = CoinTransaction.where(user_id: @buyer.id).sum(:amount)

  # The one rule every step must keep: the order holds its item price plus its choices, and the ledger holds the same.
  def assert_order_consistent(order, coins:)
    order.reload
    assert_equal coins, order.coins
    assert_equal order.base_price + order.current_option_selections.sum(&:coins_delta), order.coins
    held = order.status.in?(%w[cancelled refunded]) ? 0 : -coins
    assert_equal held, ledger_for(order).sum(:amount)
    assert Orders::OptionsCheck.call.ok?, Orders::OptionsCheck.call.problems.inspect
  end

  test "buy, change down, staff change up, buyer cancels: every step is consistent and the ledger ends at zero" do
    key = SecureRandom.hex(16)
    sign_in_as @buyer
    post_order_as(@buyer, key: key, options: { colour: "red", size: "l" }, expected_coins: 65)
    order = Order.find_by!(idempotency_key: key)
    assert_equal "Colour: Red; Size: L", order.options_labeled
    assert_order_consistent(order, coins: 65)
    assert_equal 235, balance

    patch update_options_order_path(order), params: { options: { colour: "black", size: "s" }, expected_revision: "0", expected_coins: "50" }
    assert_redirected_to order_path(order)
    assert_order_consistent(order, coins: 50)
    assert_equal 1, order.options_revision
    assert_equal 250, balance
    assert_equal %w[purchase refund], ledger_for(order).order(:id).pluck(:kind)

    as_admin(@staff) # signing in again replaces the buyer's session
    staff_do("Hold", order)
    patch options_admin_order_path(order), params: { options: { colour: "red", size: "m" }, expected_revision: "1", confirm_extra: "1" }
    assert_response :redirect
    assert_order_consistent(order, coins: 55)
    assert_equal 2, order.options_revision
    assert_equal 245, balance
    assert_equal 1, AdminAuditEvent.where(action: "order_options_changed").count

    staff_release_and_buyer_cancel(order)
    assert_order_consistent(order, coins: 55)
    assert_equal 300, balance, "after the cancel the buyer has every coin back"
    assert_equal [ "Colour: Red; Size: M" ], [ order.options_labeled ], "a cancelled order still remembers what it held"
  end

  def staff_release_and_buyer_cancel(order)
    staff_do("Release", order)
    sign_in_as @buyer
    patch cancel_order_path(order)
    assert_response :redirect
  end

  test "a stale second tab changes nothing and costs nothing" do
    order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: { "colour" => "black" })
    sign_in_as @buyer
    patch update_options_order_path(order), params: { options: { colour: "red" }, expected_revision: "0", expected_coins: "55" }
    assert_equal 55, order.reload.coins

    assert_no_difference -> { CoinTransaction.count } do
      patch update_options_order_path(order), params: { options: { size: "l" }, expected_revision: "0", expected_coins: "65" }
    end
    assert_redirected_to options_order_path(order)
    assert_equal 55, order.reload.coins
    assert_equal 1, order.options_revision
    assert_order_consistent(order, coins: 55)
  end

  test "the staff pick list and the CSV agree with what the buyers hold" do
    first = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: { "colour" => "black", "size" => "m" })
    Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: { "colour" => "black", "size" => "m" })
    Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: { "colour" => "red" })
    list = Orders::PickList.call(item_key: "tshirt")
    assert_equal [ [ "Black / M", 2 ], [ "Red", 1 ] ], list.rows.map { |row| [ row.text, row.count ] }

    csv = Orders::CsvExport.new(scope: Order.where(id: first.id)).each_line.to_a
    assert_equal "options", csv.first.strip.split(",").last.delete("\"")
    assert_includes csv.last, "Colour: Black; Size: M"
  end
end
