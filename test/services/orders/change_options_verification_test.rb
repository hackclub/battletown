require "test_helper"
require_relative "../../support/orders_helper"
require_relative "../../support/shop_options_helper"

# An independent second look at Orders::ChangeOptions and Shop::Purchase (plans/shop-options.md, 3, 4 and 11.3): long random sequences that must keep the
# coins and the ledger in step, hostile request shapes, and the edges a table of cases tends to miss. Item "tshirt" costs 50.
class Orders::ChangeOptionsVerificationTest < ActiveSupport::TestCase
  include OrdersTestHelper
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 1000)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
  end

  teardown { teardown_orders_world }

  def place(picks = { "colour" => "black", "size" => "m" }, key: "k#{SecureRandom.hex(4)}")
    Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: key, options: picks)
  end

  def ledger_for(order) = CoinTransaction.where(reference_type: "Order", reference_id: order.id).order(:id)

  def assert_in_step(order, open: true)
    order.reload
    assert_equal order.base_price + order.current_option_selections.sum(:coins_delta), order.coins
    assert_equal order.coins, -ledger_for(order).sum(:amount) if open
    assert_operator order.coins, :>, 0
    assert_equal 0, order.current_option_selections.reorder(nil).group(:shop_option_group_id).count.values.count { |count| count > 1 }
  end

  test "a long random run of changes, price edits, archives, holds and releases never lets the order and the ledger drift, and a cancel returns every coin" do
    rng = Random.new(20_261_201)
    order = place
    start_balance = Coins::Balance.total(@buyer) + order.coins
    colours = %w[black red]
    sizes = %w[s m l]

    120.times do
      case rng.rand(8)
      when 0, 1, 2
        picks = { "colour" => [ "", *colours ].sample(random: rng), "size" => [ "", *sizes ].sample(random: rng) }
        picks.delete([ "colour", "size" ].sample(random: rng)) if rng.rand(3).zero?
        actor = rng.rand(2).zero? ? [ @buyer, :buyer ] : [ @staff, :staff ]
        begin
          Orders::ChangeOptions.call(order: Order.find(order.id), by: actor.first, as: actor.last, options: picks, expected_revision: Order.find(order.id).options_revision,
                                     confirm_extra: true)
        rescue Shop::Error, Orders::NotAllowed, Orders::Invalid
          nil # refused changes (archived pick, status) write nothing: the invariant below proves it
        end
      when 3 then @shop.red.update!(coins_delta: rng.rand(0..20))
      when 4 then @shop.large.update!(coins_delta: rng.rand(0..30))
      when 5 then [ @shop.red, @shop.large, @shop.s ].sample(random: rng).update!(active: rng.rand(2).zero?)
      when 6 then Orders::Hold.call(order: Order.find(order.id), by: @staff, as: :staff) if Order.find(order.id).requested?
      when 7 then Orders::Release.call(order: Order.find(order.id), by: @staff, as: :staff) if Order.find(order.id).on_hold?
      end
      assert_in_step order
      assert_operator Coins::Balance.total(@buyer), :>=, 0
    end

    order.reload
    assert_operator order.options_revision, :>=, 10, "the run really changed the order many times"
    held_total = order.coins
    Orders::Release.call(order: order, by: @staff, as: :staff) if order.on_hold?
    Orders::Cancel.call(order: Order.find(order.id), by: @buyer, as: :buyer)
    assert_predicate order.reload, :cancelled?
    assert_equal 0, ledger_for(order).sum(:amount), "every coin held comes back, once"
    assert_equal start_balance, Coins::Balance.total(@buyer)
    assert_equal 1, ledger_for(order).where(idempotency_key: "shop:refund:#{order.id}").count
    assert_operator held_total, :>, 0
  end

  test "hostile revision and price values are refused, never a 500, and nothing is written" do
    order = place
    [ [ 1 ], { "a" => 1 }, 1.5, "1.5", "abc", "", true, "0x1" ].each do |bad|
      assert_raises(Shop::OptionsChanged, bad.inspect) do
        Orders::ChangeOptions.call(order: order, by: @buyer, as: :buyer, options: { "colour" => "red" }, expected_revision: bad)
      end
    end
    [ [ 55 ], 55.0, "55.0", "abc", "", true ].each do |bad|
      assert_raises(Shop::PriceChanged, bad.inspect) do
        Orders::ChangeOptions.call(order: order, by: @buyer, as: :buyer, options: { "colour" => "red" }, expected_revision: 0, expected_coins: bad)
      end
    end
    assert_equal [ 50, 0, 1 ], [ order.reload.coins, order.options_revision, ledger_for(order).count ]
  end

  test "hostile option shapes on a change are a friendly refusal, not an error page" do
    order = place
    [ [ "red" ], { "colour" => [ "red" ] }, { "colour" => { "x" => "y" } }, "red", 7, { "colour" => nil }, { "colour" => 3 } ].each do |bad|
      assert_raises(Shop::OptionsMalformed, bad.inspect) do
        Orders::ChangeOptions.call(order: order, by: @buyer, as: :buyer, options: bad, expected_revision: 0)
      end
    end
    assert_equal 0, order.reload.options_revision
  end

  test "a staff change by a non-admin, a buyer acting as staff and someone else acting as the buyer are all refused" do
    order = place
    assert_raises(Orders::NotAllowed) { Orders::ChangeOptions.call(order: order, by: @buyer, as: :staff, options: { "colour" => "red" }, expected_revision: 0) }
    assert_raises(Orders::NotAllowed) { Orders::ChangeOptions.call(order: order, by: @staff, as: :buyer, options: { "colour" => "red" }, expected_revision: 0) }
    assert_raises(Orders::NotAllowed) { Orders::ChangeOptions.call(order: order, by: @other, as: :buyer, options: { "colour" => "red" }, expected_revision: 0) }
    assert_raises(Orders::NotAllowed) { Orders::ChangeOptions.call(order: order, by: nil, as: :buyer, options: { "colour" => "red" }, expected_revision: 0) }
    assert_raises(Orders::NotAllowed) { Orders::ChangeOptions.call(order: order, by: @buyer, as: :system, options: { "colour" => "red" }, expected_revision: 0) }
    assert_equal [ 0, 1 ], [ order.reload.options_revision, ledger_for(order).count ]
  end

  test "a purchase of an item with a required group cannot be placed without it, by any shape of request" do
    @shop.colour.update!(required: true)
    [ {}, { "colour" => "" }, { "size" => "m" } ].each do |picks|
      assert_raises(Shop::OptionRequired, picks.inspect) { place(picks) }
    end
    assert_equal 0, Order.where(user_id: @buyer.id).count
    assert_equal 0, CoinTransaction.where(user_id: @buyer.id, kind: "purchase").count
  end

  test "the order is charged one debit of the total even when every group is chosen and every option costs" do
    order = place({ "colour" => "red", "size" => "l" })
    assert_equal 65, order.coins
    assert_equal [ -65 ], ledger_for(order).pluck(:amount)
    assert_equal 2, order.current_option_selections.count
    assert_in_step order
  end

  test "an option with the same key in two groups is resolved inside its own group" do
    fit = make_group!("tshirt", key: "fit", label: "Fit", position: 2)
    make_option!(fit, key: "m", label: "Roomy", coins_delta: 3)
    order = place({ "size" => "m", "fit" => "m" })

    assert_equal 53, order.coins
    assert_equal [ [ "Fit", "Roomy" ], [ "Size", "M" ] ], order.option_lines.map { |line| [ line.group_label, line.option_label ] }.sort
    assert_raises(Shop::OptionUnknown) { place({ "colour" => "m" }) }
  end

  test "the same key replayed after a staff change and a cancel still returns the order and charges nothing more" do
    key = "replay#{SecureRandom.hex(4)}"
    order = place({ "colour" => "black" }, key: key)
    Orders::ChangeOptions.call(order: order, by: @staff, as: :staff, options: { "colour" => "red", "size" => "l" }, expected_revision: 0, confirm_extra: true)
    Orders::Cancel.call(order: Order.find(order.id), by: @buyer, as: :buyer)
    balance = Coins::Balance.total(@buyer)

    again = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: key, options: { "colour" => "black" })

    assert_equal order.id, again.id
    assert_equal balance, Coins::Balance.total(@buyer)
    assert_raises(Shop::KeyConflict) { Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: key, options: { "colour" => "red" }) }
  end

  test "a staff change on an order whose buyer is short of coins fails cleanly in the staff wording and writes nothing, not even an audit row" do
    order = place({ "colour" => "black" })
    Coins::Ledger.debit(user: @buyer, amount: Coins::Balance.total(@buyer) - 2, kind: "purchase", idempotency_key: "drain#{SecureRandom.hex(4)}")
    audits = AdminAuditEvent.count

    error = assert_raises(Shop::InsufficientCoins) do
      Orders::ChangeOptions.call(order: order, by: @staff, as: :staff, options: { "size" => "l" }, expected_revision: 0, confirm_extra: true)
    end

    assert_match(/buyer doesn't have enough/, error.message)
    assert_equal [ 0, 50 ], [ order.reload.options_revision, order.coins ]
    assert_equal audits, AdminAuditEvent.count
    assert_equal 0, order.events.where(action: "options_changed").count
  end

  test "the pick list ignores a status that is not real and counts a changed order under what it holds now" do
    a = place({ "colour" => "black", "size" => "m" })
    place({ "colour" => "black", "size" => "m" })
    Orders::ChangeOptions.call(order: a, by: @buyer, as: :buyer, options: { "size" => "l" }, expected_revision: 0)

    list = Orders::PickList.call(item_key: "tshirt", statuses: [ "requested", "'; DROP TABLE orders; --", nil ])

    assert_equal [ [ "Black / L", 1 ], [ "Black / M", 1 ] ], list.rows.map { |row| [ row.text, row.count ] }.sort
    assert_equal 2, list.order_count
    assert_equal 0, Orders::PickList.call(item_key: "tshirt", statuses: "nonsense").order_count
    assert_equal 2, Orders::PickList.call(item_key: "tshirt", statuses: nil).order_count, "a filter the request left out is the default, not nothing"
    assert_equal 0, Orders::PickList.call(item_key: "tshirt", statuses: []).order_count
  end
end
