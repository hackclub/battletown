require "test_helper"
require_relative "../../support/orders_helper"
require "rake"

# A shipping address stays with its order whatever happens to the order: shipping, fulfilling, cancelling and refunding (by any route)
# delete nothing and set no deletion date, and the old scheduled purge does nothing. It goes only with the person (or the order).
class Orders::AddressKeepingTest < ActiveSupport::TestCase
  include OrdersTestHelper

  NOON = Time.utc(2026, 11, 10, 12)

  setup do
    setup_orders_world(coins: 1000)
    travel_to NOON
  end

  teardown do
    teardown_orders_world
    travel_back
  end

  def with_address(**options) = order_for(address: true, **options)

  def address_of(order) = OrderAddress.find_by(order_id: order.id)

  def run_task(name)
    Rake::Task.clear
    Rails.application.load_tasks
    out = StringIO.new
    original = $stdout
    $stdout = out
    Rake::Task[name].reenable
    Rake::Task[name].invoke
    out.string
  ensure
    $stdout = original
  end

  test "no status change deletes the address, sets a deletion date or writes an address_purged entry, however long after" do
    routes = {
      "ship" => ->(o) { staff_do("Ship", o) },
      "fulfil" => ->(o) { staff_do("Fulfil", o) },
      "ship then fulfil" => ->(o) { staff_do("Ship", o).then { staff_do("Fulfil", Order.find(o.id)) } },
      "hold and release" => ->(o) { staff_do("Hold", o).then { staff_do("Release", Order.find(o.id)) } },
      "buyer cancel" => ->(o) { Orders::Cancel.call(order: o, by: @buyer, as: :buyer) },
      "staff cancel" => ->(o) { staff_do("Cancel", o, reason_code: "other") },
      "staff cancel from hold" => ->(o) { staff_do("Hold", o).then { staff_do("Cancel", Order.find(o.id), reason_code: "other") } },
      "the old Shop::Cancel door" => ->(o) { Shop::Cancel.call(order: o, by: @buyer) },
      "refund after shipping" => ->(o) { staff_do("Ship", o).then { staff_do("Refund", Order.find(o.id), reason_code: "other") } },
      "refund after fulfilling" => ->(o) { staff_do("Fulfil", o).then { staff_do("Refund", Order.find(o.id), reason_code: "other") } }
    }
    kept = routes.to_h do |name, move|
      order = with_address
      address_id = address_of(order).id
      move.call(order)
      [ name, [ order, address_id ] ]
    end

    travel_to NOON + 400.days
    staff_do("Ship", with_address) # a later status change once swept every overdue address; it must not now

    kept.each do |name, (order, address_id)|
      address = address_of(order)
      assert_equal address_id, address&.id, "#{name} keeps the address"
      assert_nil address.purge_after, name
      assert_equal "1 Example Street", address.line_1, name
      assert_equal 0, order.events.where(action: "address_purged").count, name
    end
    assert_equal 0, AdminAuditEvent.where(action: "order_address_purged").count
  end

  test "a deletion date an older row still carries does nothing" do
    order = with_address
    staff_do("Ship", order)
    address_of(order).update_columns(purge_after: NOON - 1.day)
    travel_to NOON + 1.day
    staff_do("Fulfil", Order.find(order.id))
    run_task("orders:purge_addresses")
    assert_not_nil address_of(order)
  end

  test "deleting the person deletes their addresses and their offers" do
    order = with_address
    offer_addresses!(@buyer, "draft-x")
    User.where(id: @buyer.id).delete_all
    assert_equal 0, OrderAddress.where(order_id: order.id).count
    assert_equal 0, AddressOffer.where(draft_key: "draft-x").count
  end

  test "the order settings have no retention period any more" do
    assert_not_includes Orders::Config.members, :address_retention_days
    assert_not Rails.application.config_for(:orders).key?(:address_retention_days)
  end

  test "orders:purge_addresses deletes nothing, records no run and says it is off" do
    shipped = with_address.tap { |o| staff_do("Ship", o) }
    cancelled = with_address.tap { |o| staff_do("Cancel", o, reason_code: "other") }
    travel_to NOON + 400.days do
      assert_no_difference -> { OrderAddress.count } do
        assert_no_difference -> { JobRun.count } do
          assert_match(/is off.*nothing was deleted/, run_task("orders:purge_addresses"))
        end
      end
    end
    assert_not_nil address_of(shipped)
    assert_not_nil address_of(cancelled)
    assert_not_includes JobSchedule.jobs.keys, "orders:purge_addresses"
  end

  test "orders:purge_address_offers deletes expired and used offers (the short-lived lookup), never an order's address" do
    order = with_address
    offer_addresses!(@buyer, "draft-y")
    travel_to NOON + 20.minutes do
      assert_equal "orders:purge_address_offers deleted=1\n", run_task("orders:purge_address_offers")
    end
    assert_equal 0, AddressOffer.count
    assert_not_nil address_of(order)
  end
end
