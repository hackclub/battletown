require "test_helper"
require_relative "../../support/orders_helper"
require_relative "../../support/shop_options_helper"

# What the staff order page says about an order's choices and how they changed: only from the order's own copy.
class Orders::OptionHistoryTest < ActiveSupport::TestCase
  include OrdersTestHelper
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 500)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
    @order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: "history-1", options: { "colour" => "black", "size" => "m" })
  end

  teardown { teardown_orders_world }

  def change(picks) = Orders::ChangeOptions.call(order: @order, by: @staff, as: :staff, options: picks, expected_revision: @order.reload.options_revision, confirm_extra: true)

  def history = Orders::OptionHistory.new(@order.reload)

  test "it reports what the order was placed with, in group order" do
    assert_predicate history, :any?
    assert_equal "Colour: Black; Size: M", history.ordered_text
  end

  test "an order with no choices has no history and no ordered text" do
    plain = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: "history-2", options: {})
    assert_not Orders::OptionHistory.new(plain).any?
    assert_nil Orders::OptionHistory.new(plain).ordered_text
  end

  test "each change lists the groups it touched, from old to new, and leaves the others out" do
    change({ "colour" => "red" })
    change({ "colour" => "red", "size" => "l" })
    change({ "colour" => "" })
    assert_equal [ "Colour: Black to Red" ], history.changes_for(1).map(&:text)
    assert_equal [ "Size: M to L" ], history.changes_for(2).map(&:text)
    assert_equal [ "Colour: Red to no choice" ], history.changes_for(3).map(&:text)
    assert_equal "Colour: Black; Size: M", history.ordered_text, "what was ordered does not move"
    assert_empty history.changes_for(4)
  end

  test "a group that had no pick and now has one reads from no choice" do
    plain = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: "history-3", options: {})
    Orders::ChangeOptions.call(order: plain, by: @staff, as: :staff, options: { "size" => "l" }, expected_revision: 0, confirm_extra: true)
    assert_equal [ "Size: no choice to L" ], Orders::OptionHistory.new(plain.reload).changes_for(1).map(&:text)
  end

  test "it speaks the labels the order was made with, whatever the catalogue says now" do
    change({ "colour" => "red" })
    @shop.black.update!(label: "Jet")
    @shop.red.update!(label: "Crimson")
    @shop.colour.update!(label: "Shade")
    assert_equal [ "Colour: Black to Red" ], history.changes_for(1).map(&:text)
    assert_equal "Colour: Black; Size: M", history.ordered_text
  end

  test "coins_text says the price effect in words" do
    assert_equal "+5 coins", Orders::OptionHistory.coins_text(5)
    assert_equal "+1 coin", Orders::OptionHistory.coins_text(1)
    assert_equal "10 coins back", Orders::OptionHistory.coins_text(-10)
    assert_equal "1 coin back", Orders::OptionHistory.coins_text(-1)
    assert_equal "no change in price", Orders::OptionHistory.coins_text(0)
    assert_equal "no change in price", Orders::OptionHistory.coins_text(nil)
  end
end
