require "test_helper"
require_relative "../../support/sticker_helper"
require_relative "../../support/orders_helper"

# Who may change the choices on an order, and while in which status (plans/shop-options.md, 4.1). Not a move between statuses, so it is not in the
# lifecycle table; it is the one extra pure rule next to it.
class Orders::StateMachineOptionsTest < ActiveSupport::TestCase
  include StickerTestHelper
  include OrdersTestHelper

  test "the buyer while requested; staff while requested or on hold; nobody once it is sent or finished" do
    expected = { "requested" => { "buyer" => true, "staff" => true }, "on_hold" => { "buyer" => false, "staff" => true },
                 "shipped" => { "buyer" => false, "staff" => false }, "fulfilled" => { "buyer" => false, "staff" => false },
                 "cancelled" => { "buyer" => false, "staff" => false }, "refunded" => { "buyer" => false, "staff" => false } }
    assert_equal Order::STATUSES.sort, expected.keys.sort
    expected.each do |status, by_actor|
      by_actor.each { |actor, allowed| assert_equal allowed, Orders::StateMachine.options_changeable?(status, actor), "#{actor} on #{status}" }
    end
  end

  test "an unknown actor or status is never allowed, and symbols work" do
    assert_not Orders::StateMachine.options_changeable?("requested", "stranger")
    assert_not Orders::StateMachine.options_changeable?("bogus", "staff")
    assert Orders::StateMachine.options_changeable?(:requested, :buyer)
  end

  test "it is pure data: no database" do
    queries = 0
    callback = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      Order::STATUSES.product(Orders::StateMachine::ACTORS).each { |status, actor| Orders::StateMachine.options_changeable?(status, actor) }
    end
    assert_equal 0, queries
  end

  test "Order#options_changeable_by? delegates to it, and the free sticker is never changeable" do
    setup_orders_world
    order = order_for
    assert order.options_changeable_by?("buyer")
    assert order.options_changeable_by?("staff")
    staff_do("Hold", order)
    assert_not order.reload.options_changeable_by?("buyer")
    assert order.options_changeable_by?("staff")
    assert_not Shop::ClaimSticker.call(user: unlock_sticker!(@other)).options_changeable_by?("staff")
  ensure
    teardown_orders_world
  end

  test "the new setting is in the orders config, defaults to 30 and is bounded" do
    assert_equal 30, Orders::Config.current.option_changes_per_hour
    base = Rails.application.config_for(:orders)
    assert_equal 1, Orders::Config.from_hash(base.merge(option_changes_per_hour: 0)).option_changes_per_hour
    assert_equal 1000, Orders::Config.from_hash(base.merge(option_changes_per_hour: 99_999)).option_changes_per_hour
    assert_raises(KeyError) { Orders::Config.from_hash(base.except(:option_changes_per_hour)) }
  end
end
