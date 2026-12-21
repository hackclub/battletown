require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# /admin/orders/pick_list: how many orders hold each combination of choices for one item ("12 x Black / M"), for packing. Counts only.
class AdminOrdersPickListTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include ShopOptionsHelper
  include AdminSignIn

  setup do
    setup_orders_world(coins: 5000)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
    as_admin(@staff)
  end

  teardown { teardown_orders_world }

  def place(picks, item: "tshirt") = Shop::Purchase.call(user: @buyer, prize_key: item, idempotency_key: SecureRandom.hex(8), options: picks)

  def rows = css_select("table.admin-table tbody tr").map { |row| [ row.at_css("td").text.strip, row.at_css("th").children.first.text.strip ] }

  test "signed-out visitors and non-admins get a 404" do
    reset!
    get pick_list_admin_orders_path
    assert_response :not_found
    sign_in_as @buyer
    get pick_list_admin_orders_path(item: "tshirt")
    assert_response :not_found
  end

  test "without an item it offers the items that have options, and nothing else" do
    get pick_list_admin_orders_path
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "select#pick_list_item option", text: "8BitDo Pro 2"
    assert_select "select#pick_list_item option[value=custom_sticker]", 0
    assert_select "table", 0
  end

  test "with no item having options yet it says so" do
    delete_shop_options!
    get pick_list_admin_orders_path
    assert_select ".empty[data-variant=line]", text: /No item has options yet/
  end

  test "counts per combination, biggest first, with a row for orders with no choices, and the item and total" do
    3.times { place({ "colour" => "black", "size" => "m" }) }
    place({ "colour" => "red", "size" => "l" })
    2.times { place({}) }
    get pick_list_admin_orders_path(item: "tshirt")
    assert_response :success
    assert_select "h1", text: "Pick list: 8BitDo Pro 2"
    assert_select ".admin-count strong", text: "6"
    assert_equal [ [ "3", "Black / M" ], [ "2", "No choices made" ], [ "1", "Red / L" ] ], rows
    assert_select "tbody th small", text: "Colour: Black; Size: M"
    assert_select "caption", text: /8BitDo Pro 2 by combination/
    assert_select "a[href=?]", admin_shop_item_options_path("tshirt"), text: /Edit the options/
  end

  test "it shows no person: no name, Slack id or order number" do
    place({ "colour" => "black" })
    get pick_list_admin_orders_path(item: "tshirt")
    assert_no_match(/Pat Buyer|U0ORDERBUY|Order #|#\d/, css_select("main").text)
  end

  test "by default only unsent orders count; the status filter picks the others" do
    waiting = place({ "colour" => "black" })
    held = place({ "colour" => "black" })
    staff_do("Hold", held)
    sent = place({ "colour" => "red" })
    staff_do("Ship", sent, tracking: { carrier: "ups", number: "1Z999AA10123456784" })
    cancelled = place({ "colour" => "red" })
    staff_do("Cancel", cancelled, reason_code: "buyer_request")

    get pick_list_admin_orders_path(item: "tshirt")
    assert_equal [ [ "2", "Black" ] ], rows
    assert_select ".admin-count", text: /requested and on hold/

    get pick_list_admin_orders_path(item: "tshirt", status: "shipped")
    assert_equal [ [ "1", "Red" ] ], rows
    assert_select ".admin-count", text: /shipped/
    assert_select "select#pick_list_status option[selected]", text: "Shipped"
    assert_equal [ waiting.id ], Order.where(status: "requested", prize_key: "tshirt").pluck(:id) & [ waiting.id ]
  end

  test "an order whose choices were changed counts under its current choices only" do
    order = place({ "colour" => "black", "size" => "m" })
    Orders::ChangeOptions.call(order: order, by: @staff, as: :staff, options: { "colour" => "red" }, expected_revision: 0, confirm_extra: true)
    get pick_list_admin_orders_path(item: "tshirt")
    assert_equal [ [ "1", "Red / M" ] ], rows
  end

  test "it shows today's names: a renamed choice merges old and new orders under the new name" do
    place({ "colour" => "black" })
    @shop.black.update!(label: "Jet")
    place({ "colour" => "black" })
    get pick_list_admin_orders_path(item: "tshirt")
    assert_equal [ [ "2", "Jet" ] ], rows
  end

  test "it works while the flag is off (staff can still pack what was ordered)" do
    place({ "colour" => "black" })
    Flipper.disable(:shop_options)
    get pick_list_admin_orders_path(item: "tshirt")
    assert_equal [ [ "1", "Black" ] ], rows
  end

  test "an unknown item or a malformed filter is a message or ignored, never a 500" do
    get pick_list_admin_orders_path(item: "nope")
    assert_redirected_to pick_list_admin_orders_path
    assert_match(/isn't in the shop list/, flash[:alert])
    get "/admin/orders/pick_list", params: { item: [ "tshirt" ] }
    assert_redirected_to pick_list_admin_orders_path
    get "/admin/orders/pick_list", params: { item: "tshirt", status: [ "shipped" ] }
    assert_response :success
    get pick_list_admin_orders_path(item: "tshirt", status: "bogus")
    assert_response :success
    assert_select ".admin-count", text: /requested and on hold/
  end

  test "an item with no orders says so" do
    get pick_list_admin_orders_path(item: "tshirt")
    assert_select ".empty[data-variant=line]", text: /No orders for this item/
  end

  test "the queue and the item's edit page link to it" do
    get admin_orders_path
    assert_select "a[href=?]", pick_list_admin_orders_path, text: /Pick list/
    get admin_edit_shop_item_path("tshirt")
    assert_select "a[href=?]", pick_list_admin_orders_path(item: "tshirt"), text: "Pick list"
  end
end
