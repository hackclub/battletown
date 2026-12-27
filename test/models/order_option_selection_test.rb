require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

# The order's own copy of what it chose: it never follows the catalogue, and the database holds the rules the model states.
class OrderOptionSelectionTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    @user = build_user
    @shop = make_options_shop!
    @order = Order.create!(user: @user, prize_key: "tshirt", prize_name: "8BitDo Pro 2", coins: 55, base_coins: 50, kind: "purchase", idempotency_key: "k-#{SecureRandom.hex(4)}")
  end

  def db_refuses(error = ActiveRecord::StatementInvalid, &block)
    assert_raises(error) { OrderOptionSelection.transaction(requires_new: true, &block) }
  end

  # Past the model: only the database can say no.
  def raw_insert(**columns)
    row = { order_id: @order.id, shop_option_group_id: @shop.colour.id, shop_option_id: @shop.red.id, group_key: "colour", option_key: "red", group_label: "Colour",
            option_label: "Red", group_position: 0, coins_delta: 5, revision: 0, superseded_at_revision: nil, created_at: Time.current }.merge(columns)
    quoted = row.values.map { |value| OrderOptionSelection.connection.quote(value) }.join(", ")
    OrderOptionSelection.connection.execute("INSERT INTO order_option_selections (#{row.keys.join(', ')}) VALUES (#{quoted})")
  end

  test "a choice is copied with its labels, keys, group position and price" do
    selection = select!(@order, @shop.red)
    assert_equal [ "colour", "red", "Colour", "Red", 0, 5, 0, nil ],
                 selection.slice(:group_key, :option_key, :group_label, :option_label, :group_position, :coins_delta, :revision, :superseded_at_revision).values
    assert_equal @shop.colour, selection.shop_option_group
    assert_equal @shop.red, selection.shop_option
    assert_predicate selection, :current?
  end

  test "renaming, re-pricing, reordering and archiving the catalogue never changes what the order holds" do
    select!(@order, @shop.red)
    select!(@order, @shop.large)
    @shop.red.update!(label: "Crimson", coins_delta: 99, position: 7)
    @shop.large.update!(label: "Large", coins_delta: 40, active: false)
    @shop.colour.update!(label: "Shade", position: 5, active: false)
    @shop.size.update!(label: "Fit", required: true)

    lines = @order.option_lines
    assert_equal [ [ "colour", "Colour", "red", "Red", 5 ], [ "size", "Size", "l", "L", 10 ] ],
                 lines.map { |line| [ line.group_key, line.group_label, line.option_key, line.option_label, line.coins_delta ] }
    assert_equal "Colour: Red; Size: L", @order.options_labeled
  end

  test "a saved row is read-only, and cannot be deleted by the app" do
    selection = select!(@order, @shop.red)
    assert_raises(ActiveRecord::ReadOnlyRecord) { selection.update!(option_label: "Crimson") }
    assert_raises(ActiveRecord::ReadOnlyRecord) { selection.destroy }
    assert_raises(ActiveRecord::ReadOnlyRecord) { selection.delete }
    assert_equal "Red", selection.reload.option_label
  end

  test "supersede! stamps only current rows, once, and says how many" do
    first = select!(@order, @shop.red)
    assert_equal 1, OrderOptionSelection.supersede!([ first.id ], 1)
    assert_equal 0, OrderOptionSelection.supersede!([ first.id ], 2), "already replaced: the first stamp stands"
    assert_equal 1, first.reload.superseded_at_revision
    assert_not_predicate first, :current?
    assert_empty OrderOptionSelection.current.where(order: @order)
  end

  test "a replaced pick and its replacement are both kept, the order's current picks are the unstamped rows" do
    first = select!(@order, @shop.red)
    OrderOptionSelection.supersede!([ first.id ], 1)
    select!(@order, @shop.black, revision: 1, coins_delta: 0)
    assert_equal [ "Black" ], @order.option_lines.map(&:option_label)
    assert_equal [ %w[colour red] ], @order.original_signature
    assert_equal [ %w[colour black] ], @order.current_signature
    assert_equal 2, @order.option_selections.count
  end

  test "the model checks what the database checks" do
    [ { group_key: "Bad Key" }, { option_key: "" }, { option_label: "" }, { group_label: "x" * 41 }, { coins_delta: -1 }, { revision: -1 }, { group_position: -1 },
      { superseded_at_revision: 0 } ].each do |bad|
      assert_not OrderOptionSelection.snapshot_of(@shop.red, order: @order).tap { |row| row.assign_attributes(bad) }.valid?, bad.inspect
    end
    assert_predicate OrderOptionSelection.snapshot_of(@shop.red, order: @order), :valid?
  end

  test "an option cannot be named with a group it is not in" do
    row = OrderOptionSelection.snapshot_of(@shop.red, order: @order)
    row.shop_option_group = @shop.size
    assert_not row.valid?
    assert_includes row.errors[:shop_option].join, "not in that group"

    raw_insert(shop_option_group_id: @shop.size.id, group_key: "size")
    flunk "the database let an option and a group of another item meet"
  rescue ActiveRecord::InvalidForeignKey
    pass
  end

  test "the database allows one CURRENT pick per group per order, so two options of one group never both count" do
    raw_insert
    db_refuses(ActiveRecord::RecordNotUnique) { raw_insert(shop_option_id: @shop.black.id, option_key: "black", option_label: "Black", coins_delta: 0, revision: 1) }
    # A different group is fine, and so is a later revision once the earlier one is stamped.
    raw_insert(shop_option_group_id: @shop.size.id, shop_option_id: @shop.m.id, group_key: "size", group_label: "Size", option_key: "m", option_label: "M", coins_delta: 0)
    OrderOptionSelection.where(shop_option_id: @shop.red.id).update_all(superseded_at_revision: 1)
    raw_insert(shop_option_id: @shop.black.id, option_key: "black", option_label: "Black", coins_delta: 0, revision: 1)
  end

  test "a revision is written once per group and the stamp must come after it" do
    raw_insert
    db_refuses(ActiveRecord::RecordNotUnique) { raw_insert(superseded_at_revision: 1) }
    db_refuses(ActiveRecord::StatementInvalid) { raw_insert(shop_option_group_id: @shop.size.id, shop_option_id: @shop.m.id, group_key: "size", option_key: "m", superseded_at_revision: 0) }
  end

  test "the database refuses a bad key, label or delta in the copy" do
    db_refuses { raw_insert(group_key: "Bad Key") }
    db_refuses { raw_insert(option_label: "") }
    db_refuses { raw_insert(option_label: "tab\there") }
    db_refuses { raw_insert(coins_delta: -1) }
    db_refuses { raw_insert(group_position: -1) }
  end

  test "an option or a group an order used can never be deleted, even by SQL" do
    raw_insert
    db_refuses(ActiveRecord::InvalidForeignKey) { OrderOptionSelection.connection.execute("DELETE FROM shop_options WHERE id = #{@shop.red.id}") }
    db_refuses(ActiveRecord::InvalidForeignKey) { OrderOptionSelection.connection.execute("DELETE FROM shop_option_groups WHERE id = #{@shop.colour.id}") }
  end

  test "the copy goes with its order, and the catalogue stays" do
    select!(@order, @shop.red)
    Order.connection.execute("DELETE FROM orders WHERE id = #{@order.id}")
    assert_equal 0, OrderOptionSelection.count
    assert ShopOption.exists?(@shop.red.id)
    assert ShopOptionGroup.exists?(@shop.colour.id)
  end

  test "the copy goes with the person, through the order" do
    select!(@order, @shop.red)
    User.connection.execute("DELETE FROM users WHERE id = #{@user.id}")
    assert_equal 0, OrderOptionSelection.count
  end
end
