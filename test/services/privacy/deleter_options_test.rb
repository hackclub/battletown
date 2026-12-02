require "test_helper"
require_relative "../../support/orders_helper"
require_relative "../../support/shop_options_helper"

# A person who ordered with choices (plans/shop-options.md, 11.7): their order, its history and its copy of the choices go with them, the staff's options
# (catalogue, not personal) stay, and the staff audit row about the order is kept and reported as retained.
class PrivacyDeleterOptionsTest < ActiveSupport::TestCase
  include OrdersTestHelper
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 300)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
    @order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: { "colour" => "black", "size" => "m" })
    Orders::ChangeOptions.call(order: @order, by: @staff, as: :staff, options: { "colour" => "red" }, expected_revision: 0, confirm_extra: true)
  end

  teardown { teardown_orders_world }

  def subject = Privacy::TokenVerifier::Subject.new(emails: [], slack_id: nil, identity_id: @buyer.hca_uid)

  test "a dry run counts the choice rows it would delete, then the real run deletes them and keeps the catalogue and the audit row" do
    rows = OrderOptionSelection.where(order_id: @order.id).count
    assert_equal 3, rows, "two chosen at the start and one new pick after the change"

    dry = Privacy::Deleter.new(subject).call(dry_run: true)
    assert_equal rows, OrderOptionSelection.where(order_id: @order.id).count
    assert_equal rows, dry.deleted.fetch("order_option_selections")

    real = Privacy::Deleter.new(subject).call(dry_run: false)
    assert_equal dry, real
    assert_not User.exists?(@buyer.id)
    assert_equal 0, OrderOptionSelection.where(order_id: @order.id).count
    assert_equal [ 2, 5 ], [ ShopOptionGroup.count, ShopOption.count ], "the options are the shop's, not the person's"
    assert_equal 1, AdminAuditEvent.where(action: "order_options_changed").count
    assert(real.retained.any? { |entry| entry[:type] == "admin_audit_events" })
  end
end
