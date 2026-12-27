require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# Independent checks on the buyer's change page that the implementer's tests do not reach: an order made before choices existed on an item that
# has since been given a REQUIRED group, and the stylesheet's tokens.
class OrdersOptionsVerifyTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include AdminSignIn
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 300)
    @buyer.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4)
    Flipper.enable(:shop_options)
  end

  teardown do
    teardown_orders_world
  end

  def old_order
    order = order_for(@buyer)
    order.update_columns(base_coins: nil)
    order.reload
  end

  test "a group made required after the order was placed does not block changing another group on the change page" do
    order = old_order
    make_options_shop!("tshirt", required: false)
    ShopOptionGroup.find_by!(key: "colour").update!(required: true)
    Prize.reload!
    sign_in_as @buyer
    get options_order_path(order)
    assert_response :success
    # nothing is held in Colour, so the browser must not force a pick there: the service leaves such a group as it is
    assert_select "input[name='options[colour]'][required]", 0
    patch update_options_order_path(order), params: { options: { size: "l" }, expected_revision: "0", expected_coins: "60" }
    assert_redirected_to order_path(order)
    assert_equal 60, order.reload.coins
    assert_equal [ [ "size", "l" ] ], order.current_signature
  end

  test "the dropdown of a required group with nothing held can be left on Choose when saving another group" do
    order = old_order
    group = make_group!("tshirt", key: "colour", label: "Colour", required: true)
    8.times { |i| make_option!(group, key: "c#{i}", label: "C#{i}", position: i) }
    size = make_group!("tshirt", key: "size", label: "Size", position: 1)
    make_option!(size, key: "l", label: "L", coins_delta: 10)
    Prize.reload!
    sign_in_as @buyer
    get options_order_path(order)
    assert_select "select[name='options[colour]'][required]", 0
    patch update_options_order_path(order), params: { options: { colour: "", size: "l" }, expected_revision: "0", expected_coins: "60" }
    assert_redirected_to order_path(order)
    assert_equal 60, order.reload.coins
  end

  test "every stylesheet token the choices block uses is defined" do
    css = Rails.root.join("app/assets/stylesheets/shop.css").read
    defined = Dir[Rails.root.join("app/assets/stylesheets/*.css")].sum("") { |f| File.read(f) }
    used = css.scan(/var\((--[a-z0-9-]+)/).flatten.uniq
    missing = used.reject { |token| defined.include?("#{token}:") }
    assert_empty missing
  end
end
