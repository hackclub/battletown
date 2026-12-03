require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# Orders placed by the previous release (plans/shop-options.md, 9.2 and 11.9): written with none of the new columns, no choice rows, and an item that
# has since been given options. They must keep working everywhere: every page, the lifecycle, the CSV, the pick list, the reconciliation, and the one
# new thing a legacy order can do, which is receive choices while it is unsent.
class ShopOptionsDeploySafetyTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include AdminSignIn
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 300)
    @buyer.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4)
    now = Time.current
    # Raw SQL, as the previous release wrote it: base_coins stays NULL and options_revision takes its default.
    id = Order.connection.insert(Order.sanitize_sql_array([ "INSERT INTO orders (user_id, prize_key, prize_name, coins, kind, status, idempotency_key, created_at, updated_at) " \
                                                            "VALUES (?, 'tshirt', 'Plain tee', 50, 'purchase', 'requested', 'legacy-key', ?, ?)", @buyer.id, now, now ]))
    Coins::Ledger.debit(user: @buyer, amount: 50, kind: "purchase", reference: Order.find(id), idempotency_key: "shop:purchase:legacy-key")
    @legacy = Order.find(id)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
  end

  teardown { teardown_orders_world }

  test "a legacy order reads as one with no choices, whatever the item offers now" do
    assert_nil @legacy.base_coins
    assert_equal 0, @legacy.options_revision
    assert_equal [], @legacy.option_lines
    assert_nil @legacy.options_text
    assert_nil @legacy.options_labeled
    assert_equal [ 50, 0 ], [ @legacy.base_price, @legacy.options_total ]
    assert_equal [], @legacy.original_signature
  end

  test "every page that shows an order renders a legacy order, for the buyer and for staff" do
    sign_in_as @buyer
    get_orders_list
    assert_response :success
    get order_path(@legacy)
    assert_response :success
    assert_select ".shop-choices", 0
    assert_select ".shop-sums", text: /50 coins/
    as_admin(@staff)
    get admin_orders_path
    assert_response :success
    get admin_order_path(@legacy)
    assert_response :success
    get admin_user_path(@buyer)
    assert_response :success
    get pick_list_admin_orders_path(item: "tshirt")
    assert_response :success
    assert_select "td, th", text: /No choices made/
  end

  test "the CSV has an empty options cell for it and the reconciliation finds nothing wrong" do
    lines = Orders::CsvExport.new(scope: Order.where(id: @legacy.id)).each_line.to_a
    assert_equal "options", lines.first.strip.split(",").last.delete("\"")
    assert_equal '""', lines.last.strip.split(",").last
    assert Orders::OptionsCheck.call.ok?
  end

  test "the lifecycle services work on it unchanged: hold, release, cancel refunds the 50 it holds, once" do
    staff_do("Hold", @legacy)
    staff_do("Release", @legacy)
    staff_do("Cancel", @legacy, reason_code: "buyer_request")
    assert_equal "cancelled", @legacy.reload.status
    assert_equal 300, CoinTransaction.where(user_id: @buyer.id).sum(:amount)
    assert Orders::OptionsCheck.call.ok?
  end

  test "an event with an action the previous release knew still saves" do
    event = OrderEvent.create!(order: @legacy, actor_kind: "staff", actor: @staff, action: "note_added", from_status: "requested", to_status: "requested", note: "Checked the stock")
    assert_nil event.options_revision
    assert_nil event.coins_change
  end

  test "it can be given choices while unsent: base_coins is set from what it holds, and the item price rise is ignored" do
    ShopItem.find_by!(key: "tshirt").update!(coins: 80)
    result = Orders::ChangeOptions.call(order: @legacy, by: @buyer, options: { "colour" => "red" }, expected_revision: 0)
    order = result.order.reload
    assert_equal [ 50, 55, 1 ], [ order.base_coins, order.coins, order.options_revision ]
    assert_equal "Colour: Red", order.options_labeled
    assert_equal 245, CoinTransaction.where(user_id: @buyer.id).sum(:amount)
    assert Orders::OptionsCheck.call.ok?
  end
end
