require "test_helper"
require_relative "../../support/orders_helper"
require_relative "../../support/shop_options_helper"

# A heavier mixed race than the one-pair cases (plans/shop-options.md, 11.4): buyer, staff and catalogue edits acting on one order at once, round after
# round. No deadlock (every thread finishes), nothing negative, and the order, its choices and the ledger agree at the end. Real threads on real
# connections; at most four at a time, because the test pool holds five.
class Orders::ChangeOptionsStressTest < ActiveSupport::TestCase
  include OrdersTestHelper
  include ShopOptionsHelper

  self.use_transactional_tests = false

  setup do
    setup_orders_world(coins: 300)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
  end

  teardown do
    AdminAuditEvent.where(actor_id: @staff.id).delete_all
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
    threads.map { |thread| Timeout.timeout(30) { thread.value } }
  end

  test "the same key and the same choices sent by four requests at once make one order and one debit" do
    key = "same#{SecureRandom.hex(4)}"
    buy = -> { Shop::Purchase.call(user: User.find(@buyer.id), prize_key: "tshirt", idempotency_key: key, options: { "colour" => "red", "size" => "l" }) }
    outcomes = race(buy, buy, buy, buy)

    assert_equal [ :ok ] * 4, outcomes.map(&:first), outcomes.inspect
    assert_equal 1, outcomes.map { |_, order| order.id }.uniq.size
    assert_equal 1, Order.where(user_id: @buyer.id).count
    assert_equal [ -65 ], CoinTransaction.where(user_id: @buyer.id, kind: "purchase").pluck(:amount)
    assert_equal 2, OrderOptionSelection.where(order_id: outcomes.first.last.id).count
  end

  test "rounds of changes, holds, releases, a cancel and catalogue edits at once: no deadlock, and everything agrees at the end" do
    order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: "s#{SecureRandom.hex(4)}", options: { "colour" => "black", "size" => "m" })
    fresh = -> { Order.find(order.id) }
    buyer = -> { User.find(@buyer.id) }
    staff = -> { User.find(@staff.id) }
    change = lambda do |picks, by, as|
      -> { Orders::ChangeOptions.call(order: fresh.call, by: by.call, as: as, options: picks, expected_revision: fresh.call.options_revision, confirm_extra: true) }
    end
    actions = [
      change.call({ "colour" => "red" }, buyer, :buyer), change.call({ "size" => "l" }, buyer, :buyer),
      change.call({ "colour" => "red", "size" => "s" }, staff, :staff), change.call({ "colour" => "", "size" => "" }, staff, :staff),
      change.call({ "colour" => "black", "size" => "m" }, staff, :staff),
      -> { Orders::Hold.call(order: fresh.call, by: staff.call, as: :staff) }, -> { Orders::Release.call(order: fresh.call, by: staff.call, as: :staff) },
      -> { @shop.red.update!(coins_delta: rand(0..9)) }, -> { @shop.large.update!(active: [ true, false ].sample) }
    ]
    rng = Random.new(7)

    8.times do
      outcomes = race(*actions.sample(4, random: rng))
      outcomes.each do |kind, value|
        next if kind == :ok

        expected = [ Shop::Error, Orders::NotAllowed, Orders::Invalid, ActiveRecord::StaleObjectError ]
        assert expected.any? { |klass| value.is_a?(klass) }, "unexpected #{value.class}: #{value.message}"
      end
      check(fresh.call)
    end

    final_race = race(-> { Orders::Cancel.call(order: fresh.call, by: buyer.call, as: :buyer) }, change.call({ "colour" => "red" }, buyer, :buyer))
    assert(final_race.all? { |kind, value| kind == :ok || value.is_a?(Shop::Error) || value.is_a?(Orders::NotAllowed) }, final_race.inspect)
    final = fresh.call
    assert_includes %w[requested on_hold cancelled], final.status
    check(final)
  end

  def check(order)
    ledger = CoinTransaction.where(reference_type: "Order", reference_id: order.id)
    assert_equal order.base_price + order.current_option_selections.sum(:coins_delta), order.coins
    assert_equal(order.cancelled? ? 0 : order.coins, order.cancelled? ? ledger.sum(:amount) : -ledger.sum(:amount))
    assert_operator Coins::Balance.total(User.find(@buyer.id)), :>=, 0
    assert_equal 0, order.current_option_selections.reorder(nil).group(:shop_option_group_id).count.values.count { |count| count > 1 }
  end
end
