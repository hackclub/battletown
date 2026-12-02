require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

# The database is what makes "delete only if no order ever used it" true under a race: the selection insert takes a key-share lock on the
# option row, so a delete either waits for the order and then fails, or wins and the order's insert fails. Real threads on real
# connections, so this cannot run inside a rolled-back transaction.
class ShopOptionsRaceTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShopOptionsHelper

  self.use_transactional_tests = false

  setup do
    @user = verified!(build_user)
    @shop = make_options_shop!
    @order = Order.create!(user: @user, prize_key: "tshirt", prize_name: "T-shirt", coins: 30, base_coins: 30, kind: "purchase", idempotency_key: "race-#{SecureRandom.hex(4)}")
  end

  teardown do
    User.where(id: @user.id).delete_all
    delete_shop_options!
  end

  test "an order picking an option while staff delete it: never an order pointing at nothing" do
    picked = Queue.new
    resume = Queue.new
    order_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActiveRecord::Base.transaction do
          OrderOptionSelection.snapshot_of(@shop.red, order: Order.find(@order.id)).save!
          picked << true
          resume.pop # the order's transaction stays open while the delete is attempted
        end
        :committed
      end
    end
    Timeout.timeout(20) { picked.pop }
    delete_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ShopOption.find(@shop.red.id).delete
        :deleted
      rescue ActiveRecord::InvalidForeignKey
        :refused
      end
    end
    sleep 0.3 # the delete has to be waiting on the open order, not finished
    assert_nil delete_thread.join(0), "the delete waits for the order's transaction"
    resume << true
    assert_equal :committed, order_thread.value
    assert_equal :refused, delete_thread.value
    assert ShopOption.exists?(@shop.red.id)
    assert_equal 1, OrderOptionSelection.where(order_id: @order.id).count
  end

  test "the delete committing first makes the order's pick fail, and nothing dangles" do
    ShopOption.find(@shop.red.id).delete
    assert_raises(ActiveRecord::RecordInvalid, ActiveRecord::InvalidForeignKey) do
      OrderOptionSelection.snapshot_of(@shop.red, order: Order.find(@order.id)).save!
    end
    assert_equal 0, OrderOptionSelection.where(order_id: @order.id).count
  end
end
