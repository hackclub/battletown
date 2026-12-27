require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"
require "csv"

# Choice and group names are staff-written text, but they reach pages, attributes, confirm dialogs, search results and a CSV that leaves the
# building: every staff page that shows one must show it escaped.
class AdminOptionsXssTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include ShopOptionsHelper
  include AdminSignIn

  HOSTILE = [ "<img src=x onerror=alert(1)>", %("><script>alert(1)</script>), %(' onfocus='alert(1)' x=') ].freeze

  setup do
    setup_orders_world(coins: 5000)
    Flipper.enable(:shop_options)
    @shop = make_options_shop!
    as_admin(@staff)
  end

  teardown { teardown_orders_world }

  # Writes a hostile label (not an HTML-looking one the label rules would tidy) onto the group and the choice and places an order with it.
  def hostile_order(label)
    @shop.colour.update!(label: label)
    @shop.black.update!(label: label)
    Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: { "colour" => "black" })
  end

  def assert_escaped(label, page)
    assert_response :success, page
    body = response.body
    assert_not_includes body, "<img src=x", page
    assert_not_includes body, "<script>alert(1)", page
    assert_no_match(/onfocus='alert/, body, page)
    assert_select "img[onerror]", 0, page
    assert_select "script", text: /alert\(1\)/, count: 0
    assert_includes body, CGI.escapeHTML(label), "#{page} should still show the label, as text"
  end

  HOSTILE.each_with_index do |label, index|
    test "hostile label #{index + 1} is escaped on the options page, the order page, the queue and the pick list" do
      order = hostile_order(label)
      get admin_shop_item_options_path("tshirt")
      assert_escaped label, "options page"
      get admin_order_path(order)
      assert_escaped label, "order page"
      get admin_orders_path
      assert_escaped label, "queue"
      get pick_list_admin_orders_path(item: "tshirt", status: "requested")
      assert_escaped label, "pick list"
      Orders::ChangeOptions.call(order: order, by: @staff, as: :staff, options: { "colour" => "red" }, expected_revision: 0, confirm_extra: true)
      get admin_order_path(order) # the history line names the old choice
      assert_escaped label, "order page history"
    end
  end

  test "a hostile label in the add and edit forms keeps its quotes inside the attribute" do
    @shop.black.update!(label: %(" autofocus onfocus="alert(1)))
    get admin_shop_item_options_path("tshirt")
    assert_select "input#option-colour-black-label[onfocus]", 0
    assert_select "input#option-colour-black-label[value=?]", %(" autofocus onfocus="alert(1))
    assert_select "[autofocus]", 0
  end

  test "the CSV carries it as text and the search treats it as plain characters" do
    order = hostile_order(HOSTILE.first)
    post export_admin_orders_path
    assert_equal "#{HOSTILE.first}: #{HOSTILE.first}", CSV.parse(response.body, headers: true).first["options"]
    get admin_orders_path(q: "<img")
    assert_includes css_select("tbody tr").map { |row| row["id"] }, "order-#{order.id}"
    assert_not_includes response.body, "<img src=x onerror"
  end
end
