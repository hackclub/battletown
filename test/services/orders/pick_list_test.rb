require "test_helper"
require_relative "../../support/sticker_helper"
require_relative "../../support/orders_helper"
require_relative "../../support/shop_options_helper"

# The per-item pick list: counts per combination of choices, from the order's current picks, never a person.
class Orders::PickListTest < ActiveSupport::TestCase
  include StickerTestHelper
  include OrdersTestHelper
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 5000)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
  end

  teardown { teardown_orders_world }

  def place(picks, user: @buyer) = Shop::Purchase.call(user: user, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: picks)

  def list(**rest) = Orders::PickList.call(item_key: "tshirt", **rest)

  def summary(pick_list) = pick_list.rows.map { |row| [ row.text, row.count ] }

  test "counts per combination, biggest first, with the labels in group order and a row for orders with no choices" do
    3.times { place({ "colour" => "black", "size" => "m" }) }
    place({ "colour" => "black", "size" => "l" })
    place({ "colour" => "red", "size" => "l" })
    2.times { place({}) }
    pick_list = list

    assert_equal [ [ "Black / M", 3 ], [ "No choices made", 2 ], [ "Black / L", 1 ], [ "Red / L", 1 ] ], summary(pick_list)
    assert_equal 7, pick_list.order_count
    assert_equal "8BitDo Pro 2", pick_list.item_name
    assert_equal [ [ "Colour", "Black" ], [ "Size", "M" ] ], pick_list.rows.first.parts
    assert_equal [], pick_list.rows.find { |row| row.text == "No choices made" }.parts
  end

  test "a group that was left empty is simply absent from the combination" do
    place({ "size" => "m" })
    assert_equal [ [ "M", 1 ] ], summary(list)
    assert_equal [ [ [ "Size", "M" ] ] ], list.rows.map(&:parts)
  end

  test "legacy orders with no rows count as no choices" do
    Order.create!(user: @buyer, prize_key: "tshirt", prize_name: "8BitDo Pro 2", coins: 50, kind: "purchase", idempotency_key: "legacy")
    assert_equal [ [ "No choices made", 1 ] ], summary(list)
  end

  test "only unsent orders by default, and a status filter picks the others" do
    place({ "colour" => "red" })
    held = place({ "colour" => "red" })
    sent = place({ "colour" => "black" })
    gone = place({ "colour" => "black" })
    staff_do("Hold", held)
    staff_do("Ship", sent)
    Orders::Cancel.call(order: gone, by: @buyer, as: :buyer)

    assert_equal [ [ "Red", 2 ] ], summary(list)
    assert_equal [ [ "Black", 1 ] ], summary(list(statuses: %w[shipped]))
    assert_equal [ [ "Red", 2 ], [ "Black", 1 ] ], summary(list(statuses: %w[requested on_hold shipped]))
    assert_equal [ [ "Black", 1 ] ], summary(list(statuses: %w[cancelled]))
    assert_equal [], summary(list(statuses: [ "bogus" ])), "an unknown status matches nothing"
  end

  test "it counts what an order holds now, not what it first chose" do
    order = place({ "colour" => "black", "size" => "m" })
    Orders::ChangeOptions.call(order: order, by: @buyer, as: :buyer, options: { "colour" => "red" }, expected_revision: 0)
    assert_equal [ [ "Red / M", 1 ] ], summary(list)
  end

  test "it shows live labels, so a renamed option merges old and new orders under one row" do
    place({ "colour" => "black" })
    @shop.black.update!(label: "Jet")
    place({ "colour" => "black" })
    assert_equal [ [ "Jet", 2 ] ], summary(list)
  end

  test "an archived option and an archived group are still counted for the orders that hold them" do
    place({ "colour" => "red", "size" => "l" })
    @shop.red.update!(active: false)
    @shop.size.update!(active: false)
    assert_equal [ [ "Red / L", 1 ] ], summary(list)
  end

  test "other items and the free sticker are not mixed in, and an unknown item is an empty list" do
    Shop::Purchase.call(user: @buyer, prize_key: "enamel_pin", idempotency_key: "pin", options: {})
    Shop::ClaimSticker.call(user: unlock_sticker!(@buyer))
    place({ "colour" => "red" })

    assert_equal [ [ "Red", 1 ] ], summary(list)
    assert_equal [ [ "No choices made", 1 ] ], summary(Orders::PickList.call(item_key: "enamel_pin"))
    empty = Orders::PickList.call(item_key: "nothing")
    assert_equal [ [], 0, nil ], [ empty.rows, empty.order_count, empty.item_name ]
  end

  test "it names no one: the rows hold labels and counts only" do
    place({ "colour" => "red" })
    assert_no_match(/Pat|Buyer|#{@buyer.id}|U0ORDERBUY/, list.rows.inspect)
  end

  test "it makes a fixed number of queries however many orders there are" do
    5.times { place({ "colour" => "red", "size" => "m" }) }
    few = count_queries { list }
    10.times { place({ "colour" => "black", "size" => "l" }) }
    assert_equal few, count_queries { list }
  end

  private

  def count_queries
    count = 0
    callback = ->(_name, _start, _finish, _id, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:sql].start_with?("SAVEPOINT", "RELEASE") }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    count
  end
end
