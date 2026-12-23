require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# The staff queue shows each order's choices under the item, finds them in the search, and reads them without a query per row.
class AdminOrdersOptionsQueueTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include ShopOptionsHelper
  include AdminSignIn

  setup do
    setup_orders_world(coins: 5000)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
    @black = place({ "colour" => "black", "size" => "m" })
    @red = place({ "colour" => "red" })
    @legacy = Order.create!(user: @buyer, prize_key: "tshirt", prize_name: "8BitDo Pro 2", coins: 50, kind: "purchase", idempotency_key: "legacy-queue")
    as_admin(@staff)
  end

  teardown { teardown_orders_world }

  def place(picks) = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: picks)

  def listed(**params)
    get admin_orders_path(**params)
    css_select("tbody tr").map { |row| row["id"].delete_prefix("order-").to_i }
  end

  test "each order line shows its choices; an order with none shows no choices line" do
    get admin_orders_path
    assert_select "tr#order-#{@black.id} .admin-order-choices", text: "Choices: Black / M"
    assert_select "tr#order-#{@red.id} .admin-order-choices", text: "Choices: Red"
    assert_select "tr#order-#{@legacy.id} .admin-order-choices", 0
  end

  test "the queue shows the order's own copy: renamed or archived choices change nothing there" do
    @shop.black.update!(label: "Jet", active: false)
    get admin_orders_path
    assert_select "tr#order-#{@black.id} .admin-order-choices", text: "Choices: Black / M"
  end

  test "the search finds a choice or a group name as well as the item name and order number" do
    assert_equal [ @black.id ], listed(q: "black")
    assert_equal [ @red.id ], listed(q: "RED")
    assert_equal [ @black.id, @red.id ].sort, listed(q: "colour").sort
    assert_equal [ @black.id ], listed(q: "size")
    assert_equal [ @black.id, @red.id, @legacy.id ].sort, listed(q: "8bitdo").sort
    assert_equal [ @red.id ], listed(q: "##{@red.id}")
    assert_select "label[for=q]", text: /choices \(for example Black \/ XL\)/
  end

  test "the search sees what the order holds now, not what it had before a change" do
    Orders::ChangeOptions.call(order: @black, by: @staff, as: :staff, options: { "colour" => "red" }, expected_revision: 0, confirm_extra: true)
    assert_empty listed(q: "black")
    assert_includes listed(q: "red"), @black.id
  end

  test "the search takes % and _ as plain characters and never reads a person's name" do
    assert_empty listed(q: "%")
    assert_empty listed(q: "bl_ck")
    assert_empty listed(q: "Pat Buyer")
    assert_empty listed(q: "U0ORDERBUY")
  end

  test "the CSV of a search carries the choices of exactly those orders" do
    post export_admin_orders_path, params: { q: "black" }
    table = CSV.parse(response.body, headers: true)
    assert_equal [ "Colour: Black; Size: M" ], table.map { |row| row["options"] }
  end

  test "reading the queue costs the same number of queries for three orders as for thirty" do
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" } # cached ones count too: the query cache would hide a per-row query
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get admin_orders_path }
      assert_response :success
      queries
    end
    count.call # warm
    few = count.call
    27.times { place({ "colour" => "red", "size" => "l" }) }
    assert_equal few, count.call, "queries grew with the number of orders"
  end
end
