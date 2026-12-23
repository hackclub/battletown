require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# Independent checks of the staff options editor and order panel that the implementer's tests do not reach: hostile numbers and text, an item that
# is archived, the sticker order, the staff reminder, and the sum of ledger rows after a staff change.
class AdminShopOptionsVerifyTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include ShopOptionsHelper
  include AdminSignIn

  setup do
    setup_orders_world(coins: 500)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
    as_admin(@staff)
  end

  teardown { teardown_orders_world }

  def page = "/admin/shop/tshirt/options"

  def place(picks) = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: picks)

  test "hostile numbers on a choice are refused with a message, never a 500 or a silent zero" do
    [ "abc", "5.5", "-1", "1e3", "99999999999999999999", " " ].each do |bad|
      patch "#{page}/groups/colour/options/red", params: { shop_option: { coins_delta: bad, lock_version: @shop.red.reload.lock_version } }
      assert_response :unprocessable_content, "delta #{bad.inspect}"
      assert_equal 5, @shop.red.reload.coins_delta, "delta #{bad.inspect} must not be saved"
    end
  end

  test "a position that is not a number is refused, not turned into 0" do
    [ "abc", "-1", "5.5", "99999999999999999999" ].each do |bad|
      patch "#{page}/groups/size", params: { shop_option_group: { position: bad, lock_version: @shop.size.reload.lock_version } }
      assert_response :unprocessable_content, bad
      assert_equal 1, @shop.size.reload.position, "position #{bad.inspect} must not be saved"
      post "#{page}/groups/size/options", params: { shop_option: { key: "xl", label: "XL", position: bad } }
      assert_response :unprocessable_content, bad
    end
    assert_nil ShopOption.find_by(key: "xl")
  end

  test "a label with a NUL byte or a newline is refused or tidied, never a 500" do
    post "#{page}/groups", params: { shop_option_group: { key: "bad", label: "Bad\u0000Name" } }
    assert_response :unprocessable_content
    post "#{page}/groups/size/options", params: { shop_option: { key: "xl", label: "X\nL" } }
    assert_response :see_other
    assert_equal "X L", ShopOption.find_by!(key: "xl").label
  end

  test "an archived item still has its options page" do
    ShopItem.find_by!(key: "tshirt").update!(active: false)
    get page
    assert_response :success
  end

  test "the staff panel reminds that the variant sent may differ and to put a change in the note" do
    order = place({ "colour" => "black" })
    get admin_order_path(order)
    assert_select "section[aria-labelledby=order-options]", text: /may be different|may differ/i
    assert_select "section[aria-labelledby=order-options]", text: /note/i
  end

  test "a sticker order shows no choices panel and refuses a change" do
    sticker = Order.create!(user: @buyer, prize_key: "custom_sticker", prize_name: "Sticker", coins: 0, kind: "signup_sticker", idempotency_key: "sticker-#{SecureRandom.hex(4)}")
    get admin_order_path(sticker)
    assert_select "section[aria-labelledby=order-options]", 0
    patch options_admin_order_path(sticker), params: { options: { colour: "red" }, expected_revision: "0", confirm_extra: "1" }
    assert_equal 0, sticker.reload.options_revision
  end

  test "a missing or foreign order id on the options write is a 404" do
    patch options_admin_order_path(id: 99_999_999), params: { options: { colour: "red" }, expected_revision: "0" }
    assert_response :not_found
  end

  test "omitting options entirely changes nothing and is not an error" do
    order = place({ "colour" => "black" })
    before = CoinTransaction.count
    patch options_admin_order_path(order), params: { expected_revision: "0" }
    assert_redirected_to admin_order_path(order)
    assert_equal before, CoinTransaction.count
    assert_equal 0, order.reload.options_revision
  end

  test "the ledger for the order stays equal to what it holds after a staff increase then a decrease" do
    order = place({ "colour" => "black", "size" => "m" })
    patch options_admin_order_path(order), params: { options: { colour: "red", size: "l" }, expected_revision: "0", confirm_extra: "1" }
    order.reload
    assert_equal 65, order.coins
    patch options_admin_order_path(order), params: { options: { colour: "black", size: "s" }, expected_revision: order.options_revision.to_s }
    order.reload
    assert_equal 50, order.coins
    assert_equal(-order.coins, CoinTransaction.where(reference_type: "Order", reference_id: order.id).sum(:amount), "the ledger rows for the order add up to what it holds")
  end
end

class AdminShopOptionsSearchVerifyTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include ShopOptionsHelper
  include AdminSignIn

  setup do
    setup_orders_world(coins: 900)
    make_options_shop!
    Flipper.enable(:shop_options)
    as_admin(@staff)
  end

  teardown { teardown_orders_world }

  def place(picks) = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: picks)

  test "a choice search stays inside the status and kind filters (the OR is one group)" do
    live = place({ "colour" => "red" })
    gone = place({ "colour" => "red" })
    Orders::Cancel.call(order: gone, by: @staff, as: :staff, reason_code: "other", note: nil)
    other = place({ "colour" => "black" })
    get admin_orders_path(status: "requested", q: "Red")
    assert_response :success
    assert_select "tr#order-#{live.id}"
    assert_select "tr#order-#{gone.id}", 0
    assert_select "tr#order-#{other.id}", 0
    # a number matching another order's id still stays inside the filter
    get admin_orders_path(status: "cancelled", q: other.id.to_s)
    assert_select "tr#order-#{other.id}", 0
  end

  test "the export of a choice search leaves out the orders outside the filter and shows the choices last" do
    live = place({ "colour" => "red", "size" => "l" })
    place({ "colour" => "black" })
    post export_admin_orders_path, params: { q: "Red" }
    rows = CSV.parse(response.body)
    assert_equal "options", rows.first.last
    assert_equal 2, rows.size
    assert_equal live.id.to_s, rows.second.first
    assert_equal "Colour: Red; Size: L", rows.second.last
  end

  test "a hostile group label in the CSV is text, not a formula" do
    ShopOptionGroup.find_by!(key: "colour").update!(label: "=HYPERLINK(\"x\")")
    order = place({ "colour" => "red" })
    post export_admin_orders_path
    assert_includes response.body, "'=HYPERLINK"
    assert_equal order.id.to_s, CSV.parse(response.body).second.first
  end
end

class AdminShopOptionsMarkupVerifyTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include ShopOptionsHelper
  include AdminSignIn

  setup do
    setup_orders_world(coins: 900)
    make_options_shop!(required: false)
    ShopOption.find_by!(key: "m").group.options.create!(key: "xl", label: "XL", coins_delta: 12)
    %w[xxl xxxl one two].each { |key| ShopOption.create!(group: ShopOptionGroup.find_by!(key: "size"), key: key, label: key.upcase) } # more than six: a dropdown
    Flipper.enable(:shop_options)
    as_admin(@staff)
  end

  teardown { teardown_orders_world }

  def assert_labelled_and_unique(label)
    ids = css_select("[id]").map { |node| node["id"] }
    assert_equal ids.uniq.size, ids.size, "#{label}: duplicate ids #{ids.tally.select { |_, n| n > 1 }.keys}"
    css_select("input:not([type=hidden]):not([type=submit]), select, textarea").each do |field|
      named = field["aria-label"].present? || field["aria-labelledby"].present? ||
              (field["id"].present? && css_select("label[for='#{field['id']}']").any?) || field.ancestors("label").any?
      assert named, "#{label}: a #{field.name} (#{field['name']}) has no label"
    end
  end

  test "the order page, the pick list and the editor have unique ids and a label on every field, with a dropdown group too" do
    order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: { "colour" => "red", "size" => "m" })
    get admin_order_path(order)
    assert_select "select[name='options[size]']"
    assert_labelled_and_unique("order page")
    get pick_list_admin_orders_path(item: "tshirt")
    assert_labelled_and_unique("pick list")
    get "/admin/shop/tshirt/options"
    assert_labelled_and_unique("editor")
  end

  test "the staff change form works with a dropdown group: choosing from it changes the order" do
    order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: { "colour" => "black", "size" => "m" })
    patch options_admin_order_path(order), params: { options: { colour: "black", size: "xl" }, expected_revision: "0", expected_coins: "62", confirm_extra: "1" }
    assert_equal [ 62, 1 ], [ order.reload.coins, order.options_revision ]
  end
end

class AdminPickListVerifyTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include ShopOptionsHelper
  include AdminSignIn

  setup do
    setup_orders_world(coins: 900)
    make_options_shop!("tshirt")
    as_admin(@staff)
  end

  teardown { teardown_orders_world }

  test "an item without groups, asked for by key, is the selected item and counts its orders as no choices made" do
    order_for(@buyer, prize: "custom_sticker")
    get pick_list_admin_orders_path(item: "custom_sticker")
    assert_response :success
    assert_select "select#pick_list_item option[selected][value=custom_sticker]"
    assert_select "tbody th", text: /No choices made/
  end
end

class AdminArchivedItemOrderVerifyTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include ShopOptionsHelper
  include AdminSignIn

  setup do
    setup_orders_world(coins: 900)
    make_options_shop!("tshirt")
    Flipper.enable(:shop_options)
    @order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: { "colour" => "red" })
    as_admin(@staff)
  end

  teardown { teardown_orders_world }

  test "the order page of an item taken out of the shop still opens and shows what the order holds" do
    ShopItem.find_by!(key: "tshirt").update!(active: false)
    get admin_order_path(@order)
    assert_response :success
    assert_select "dd", text: "Colour: Red"
    get admin_orders_path
    assert_response :success
  end

  test "changing choices on an order whose item was taken out of the shop works and keeps the ledger in step" do
    ShopItem.find_by!(key: "tshirt").update!(active: false)
    patch options_admin_order_path(@order), params: { options: { colour: "black" }, expected_revision: "0", expected_coins: "50" }
    assert_response :see_other
    assert_equal [ 1, 50 ], [ @order.reload.options_revision, @order.coins ], "staff can still fix an unsent order of an archived item, and the price follows"
    assert_equal(-@order.coins, CoinTransaction.where(reference_type: "Order", reference_id: @order.id).sum(:amount))
  end
end
