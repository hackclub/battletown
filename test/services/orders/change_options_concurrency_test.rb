require "test_helper"
require_relative "../../support/orders_helper"
require_relative "../../support/shop_options_helper"

# Real threads on real connections (plans/shop-options.md, 11.4): the user lock serialises a change against another change, a cancel, a ship and
# a purchase on the same balance, and the option row locks make an archive or a delete wait. Each test makes its own users and deletes them.
class Orders::ChangeOptionsConcurrencyTest < ActiveSupport::TestCase
  include OrdersTestHelper
  include ShopOptionsHelper

  self.use_transactional_tests = false

  setup do
    setup_orders_world(coins: 200)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
    @order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: "c#{SecureRandom.hex(4)}", options: { "colour" => "black", "size" => "m" })
  end

  teardown do
    AdminAuditEvent.where(actor_id: @staff.id).delete_all # a staff change commits its audit row, and the user delete does not take it
    User.where(id: [ @buyer.id, @staff.id, @other.id ]).delete_all
    delete_shop_options!
    teardown_orders_world
  end

  def race(*blocks)
    gate = Queue.new
    ready = Queue.new
    threads = blocks.map do |block|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          gate.pop
          [ :ok, block.call ]
        rescue StandardError => error
          [ :error, error ]
        end
      end
    end
    blocks.size.times { Timeout.timeout(20) { ready.pop } }
    blocks.size.times { gate << true }
    threads.map(&:value)
  end

  def fresh = Order.find(@order.id)

  def buyer_change(picks, revision: 0) = -> { Orders::ChangeOptions.call(order: fresh, by: User.find(@buyer.id), as: :buyer, options: picks, expected_revision: revision) }

  def ledger = CoinTransaction.where(reference_type: "Order", reference_id: @order.id)

  def assert_consistent(open: true)
    order = fresh
    assert_equal order.base_price + order.current_option_selections.sum(:coins_delta), order.coins
    assert_equal order.coins, -ledger.sum(:amount) if open
    assert_operator Coins::Balance.total(@buyer), :>=, 0
  end

  test "the same change submitted twice at once: one does it, one is a no-op, one ledger row" do
    outcomes = race(buyer_change({ "colour" => "red" }), buyer_change({ "colour" => "red" }))

    assert_equal [ :ok, :ok ], outcomes.map(&:first)
    assert_equal [ :changed?, :unchanged? ].sort, outcomes.map { |_, result| result.changed? ? :changed? : :unchanged? }.sort
    assert_equal 1, ledger.where("idempotency_key LIKE 'shop:options:%'").count
    assert_equal [ 55, 1 ], [ fresh.coins, fresh.options_revision ]
    assert_consistent
  end

  test "two different changes at once: one wins, the other is told the choices changed, and the ledger matches the winner" do
    outcomes = race(buyer_change({ "colour" => "red" }), buyer_change({ "size" => "l" }))

    assert_equal 1, outcomes.count { |kind, _| kind == :ok }
    assert_kind_of Shop::OptionsChanged, outcomes.find { |kind, _| kind == :error }.last
    assert_equal 1, fresh.options_revision
    assert_includes [ 55, 60 ], fresh.coins
    assert_equal 1, fresh.current_option_selections.where(revision: 1).count
    assert_consistent
  end

  test "a change racing the buyer's cancel: whichever arrives first, coins and ledger agree" do
    outcomes = race(buyer_change({ "colour" => "red", "size" => "l" }),
                    -> { Orders::Cancel.call(order: fresh, by: User.find(@buyer.id), as: :buyer) })
    order = fresh

    assert_equal "cancelled", order.status
    assert_equal 200, Coins::Balance.total(@buyer), "everything held came back, once"
    assert_equal 0, ledger.sum(:amount)
    assert_equal 1, ledger.where(kind: "refund", idempotency_key: "shop:refund:#{order.id}").count
    change_outcome = outcomes.first
    if change_outcome.first == :ok
      assert_equal 65, order.coins, "the change came first, so the cancel refunded the new total"
    else
      assert_kind_of Orders::NotAllowed, change_outcome.last
      assert_equal 50, order.coins
    end
  end

  test "a change racing a staff ship: shipped wins and the change is refused, or the change lands first and the ship goes ahead" do
    give_address!(fresh)
    outcomes = race(buyer_change({ "colour" => "red" }),
                    -> { Orders::Ship.call(order: fresh, by: User.find(@staff.id), as: :staff, tracking: { carrier: "ups", number: "1Z999AA10123456784" }) })
    order = fresh

    assert_equal "shipped", order.status
    assert_equal :ok, outcomes.last.first
    if outcomes.first.first == :ok
      assert_equal 55, order.coins
    else
      assert_kind_of Orders::NotAllowed, outcomes.first.last
      assert_equal 50, order.coins
    end
    assert_consistent
  end

  test "two dearer changes on one balance can never take it below zero" do
    CoinTransaction.where(user: @buyer, kind: "adjustment").delete_all
    give_coins(@buyer, 56) # 6 left after the order's 50: +5 (Red) fits once, +15 does not fit after it
    outcomes = race(buyer_change({ "colour" => "red" }), buyer_change({ "size" => "l" }))

    assert_operator Coins::Balance.total(@buyer), :>=, 0
    assert_equal 1, outcomes.count { |kind, _| kind == :ok }
    assert_consistent
  end

  test "staff and the buyer changing at once are serialised: one wins, the other is refused as stale" do
    outcomes = race(buyer_change({ "colour" => "red" }),
                    -> { Orders::ChangeOptions.call(order: fresh, by: User.find(@staff.id), as: :staff, options: { "size" => "s" }, expected_revision: 0, confirm_extra: true) })

    assert_equal 1, outcomes.count { |kind, _| kind == :ok }
    assert_kind_of Shop::OptionsChanged, outcomes.find { |kind, _| kind == :error }.last
    assert_consistent
  end

  test "staff archiving an option while a change to it is in flight: the order is valid, or the change is refused, never a dangling pick" do
    outcomes = race(buyer_change({ "colour" => "red" }), -> { ShopOption.find(@shop.red.id).update!(active: false) })
    order = fresh

    assert_equal :ok, outcomes.last.first
    if outcomes.first.first == :ok
      assert_equal "red", order.current_option_selections.find_by!(group_key: "colour").option_key
    else
      assert_kind_of Shop::OptionUnavailable, outcomes.first.last
      assert_equal "black", order.current_option_selections.find_by!(group_key: "colour").option_key
    end
    assert_consistent
  end

  test "staff deleting an option while an order is choosing it: the order is made or the delete fails, never both" do
    user = verified!(build_user)
    give_coins(user, 200)
    outcomes = race(-> { Shop::Purchase.call(user: User.find(user.id), prize_key: "tshirt", idempotency_key: "d1", options: { "colour" => "red" }) },
                    -> { ShopOption.find(@shop.red.id).destroy! }) # destroy! so a refusal (the guard aborts, or the foreign key trips) is an :error, not a quiet false
    purchase, delete = outcomes

    if purchase.first == :ok
      assert_equal :error, delete.first, "a used option can never be deleted"
      assert ShopOption.exists?(@shop.red.id)
      assert_equal "red", purchase.last.current_option_selections.sole.option_key
    else
      assert_kind_of Shop::OptionsError, purchase.last
      assert_equal 0, Order.where(user_id: user.id).count
      assert_equal 200, Coins::Balance.total(user)
    end
  ensure
    User.where(id: user.id).delete_all
  end

  test "two buys on one balance, with choices, still sell only what the coins cover" do
    user = verified!(build_user)
    give_coins(user, 60)
    outcomes = race(-> { Shop::Purchase.call(user: User.find(user.id), prize_key: "tshirt", idempotency_key: "b1", options: { "colour" => "red" }) },
                    -> { Shop::Purchase.call(user: User.find(user.id), prize_key: "tshirt", idempotency_key: "b2", options: { "colour" => "red" }) })

    assert_equal 1, outcomes.count { |kind, _| kind == :ok }
    assert_kind_of Shop::InsufficientCoins, outcomes.find { |kind, _| kind == :error }.last
    assert_equal 5, Coins::Balance.total(user)
  ensure
    User.where(id: user.id).delete_all
  end
end
