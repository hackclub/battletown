require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/orders_helper"
require_relative "../support/shop_options_helper"

# An audit row holds short strings (AdminAudit::Metadata): the one a staff option change writes lists the groups that changed, by key. An item may have six
# groups with 40-character keys, so the list must be shortened, never refused: a refused audit row rolls the whole change back as a 500.
class ShopOptionsAuditLimitsTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include OrdersTestHelper
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 600)
    Flipper.enable(:shop_options)
    @shop = make_options_shop!
  end

  teardown { teardown_orders_world }

  # An item with `keys.size` groups, each with choices "a" and "b"; an order holding "a" in every group.
  def order_with_groups(keys)
    ShopOption.delete_all
    ShopOptionGroup.delete_all
    groups = keys.each_with_index.map { |key, index| make_group!("custom_sticker", key: key, label: "Group #{index}", position: index) }
    groups.each { |group| [ make_option!(group, key: "a", label: "A"), make_option!(group, key: "b", label: "B", position: 1) ] }
    Prize.reload!
    order = Shop::Purchase.call(user: @buyer, prize_key: "custom_sticker", idempotency_key: SecureRandom.hex(16), options: keys.to_h { |key| [ key, "a" ] })
    [ order, keys.to_h { |key| [ key, "b" ] } ]
  end

  def change_as_staff(order, picks)
    as_admin(@staff)
    patch options_admin_order_path(order), params: { options: picks, expected_revision: "0" }
  end

  def audit_row = AdminAuditEvent.where(action: "order_options_changed").sole

  test "a staff change touching every group of an item with long group keys goes through and is audited, instead of being refused for an over-long audit string" do
    keys = Array.new(ShopOptionGroup::MAX_PER_ITEM) { |i| "group#{i}#{'x' * 34}" }
    order, flip = order_with_groups(keys)
    assert_equal 6, order.option_lines.size

    change_as_staff(order, flip)

    assert_response :see_other, "the change should redirect back to the order, not fail with #{response.status}"
    assert_equal 1, order.reload.options_revision
    assert_equal %w[b], order.option_lines.map(&:option_key).uniq
    metadata = audit_row.metadata
    assert_operator metadata["groups_changed"].length, :<=, AdminAudit::Metadata::MAX_STRING
    assert_equal 6, metadata["groups_changed_count"], "the count says how many changed even when the list is shortened"
    assert_match(/\+\d more\z/, metadata["groups_changed"])
    assert_empty AdminAudit::Metadata.problems(metadata)
  end

  test "a short list of keys is written whole, with its count and no tail" do
    order, flip = order_with_groups(%w[colour size])
    change_as_staff(order, flip)
    assert_response :see_other
    assert_equal "colour size", audit_row.metadata["groups_changed"]
    assert_equal 2, audit_row.metadata["groups_changed_count"]
  end

  test "keys that would read as a phone number together never make the audit row invalid" do
    order, flip = order_with_groups(%w[1234567 8901234])
    change_as_staff(order, flip)
    assert_response :see_other, "digits only keys joined by a space look like a phone number to the audit's checks"
    assert_empty AdminAudit::Metadata.problems(audit_row.metadata)
    assert_equal 2, audit_row.metadata["groups_changed_count"]
  end

  test "the audit row never holds a label" do
    order, flip = order_with_groups(%w[colour size])
    change_as_staff(order, flip)
    assert_no_match(/Group \d|\bA\b|\bB\b/, audit_row.metadata.to_json)
  end
end
