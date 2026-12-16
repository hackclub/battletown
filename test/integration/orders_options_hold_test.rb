require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# A buyer whose order the team has put on hold sees it as Requested (a hold is never named to them), but has no Change choices or Cancel button. They are told
# why in plain words, on the order page and when they open the choices page by hand, and a form made before the hold says why it did nothing.
class OrdersOptionsHoldTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include AdminSignIn
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 300)
    [ @buyer, @other ].each { |user| user.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4) }
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
    @order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: "hold-#{SecureRandom.hex(6)}", options: { "colour" => "black", "size" => "m" })
  end

  teardown do
    teardown_orders_world
    Rack::Attack.cache.store.clear
    Rack::Attack.enabled = false
  end

  def text_of_page = CGI.unescapeHTML(response.body)

  test "a requested order says nothing about waiting and has both buttons" do
    sign_in_as @buyer
    get order_path(@order)
    assert_select "#order-paused", 0
    assert_select "a[href='#{options_order_path(@order)}']", text: "Change choices"
    assert_select "button", text: "Cancel order"
  end

  test "a held order explains why it has no Change choices or Cancel button, without naming the hold" do
    staff_do("Hold", @order)
    sign_in_as @buyer
    get order_path(@order)
    assert_select "#order-paused", text: OrdersController::ORDER_PAUSED
    assert_select "a[href='#{options_order_path(@order)}']", 0
    assert_select "button", text: "Cancel order", count: 0
    assert_select ".shop-status", text: "Requested"
    assert_no_match(/\bhold\b/i, css_select("main").to_s, "the buyer is never told it is a hold")
  end

  test "opening the choices page of a held order goes back to the order with the explanation, not the generic refusal" do
    staff_do("Hold", @order)
    sign_in_as @buyer
    get options_order_path(@order)
    assert_redirected_to order_path(@order)
    follow_redirect!
    assert_select ".toast[data-category='error']", text: /#{Regexp.escape(OrdersController::ORDER_PAUSED)}/
    assert_no_match(/can't be changed any more/, text_of_page)
  end

  test "a form made before the hold is refused with the same explanation and nothing is written" do
    sign_in_as @buyer
    revision = @order.options_revision
    staff_do("Hold", @order)
    assert_no_difference -> { CoinTransaction.count } do
      patch update_options_order_path(@order), params: { options: { "colour" => "red", "size" => "m" }, expected_revision: revision.to_s, expected_coins: "55" }
    end
    assert_redirected_to order_path(@order)
    follow_redirect!
    assert_match(/#{Regexp.escape(OrdersController::ORDER_PAUSED)}/, text_of_page)
    assert_equal 0, @order.reload.options_revision
  end

  test "an order that is past changing keeps the plain refusal" do
    staff_do("Ship", @order)
    sign_in_as @buyer
    get options_order_path(@order)
    assert_redirected_to order_path(@order)
    follow_redirect!
    assert_match(/The choices on this order can't be changed any more\./, text_of_page)
    assert_select "#order-paused", 0
  end

  test "a price that moved says so in its own words, not the purchase wording" do
    sign_in_as @buyer
    @shop.red.update!(coins_delta: 9)
    patch update_options_order_path(@order), params: { options: { "colour" => "red", "size" => "m" }, expected_revision: "0", expected_coins: "55" }
    follow_redirect!
    assert_match(/The price of these choices changed\. Check the new total and try again\./, text_of_page)
    assert_no_match(/place the order again/, text_of_page)
  end
end
