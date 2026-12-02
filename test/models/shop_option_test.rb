require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

class ShopOptionTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    @user = build_user
    @group = make_group!("tshirt", key: "colour", label: "Colour")
  end

  def build(**attributes)
    ShopOption.new({ group: @group, key: "black", label: "Black" }.merge(attributes))
  end

  def db_refuses(error = ActiveRecord::StatementInvalid, &block)
    assert_raises(error) { ShopOption.transaction(requires_new: true, &block) }
  end

  # Past the model and `normalizes`: only the database can say no.
  def raw_insert(**columns)
    row = { shop_option_group_id: @group.id, key: "black", label: "Black", coins_delta: 0, position: 0, active: true, lock_version: 0,
            created_at: Time.current, updated_at: Time.current }.merge(columns)
    quoted = row.values.map { |value| ShopOption.connection.quote(value) }.join(", ")
    ShopOption.connection.execute("INSERT INTO shop_options (#{row.keys.join(', ')}) VALUES (#{quoted})")
  end

  def order_for(coins: 50)
    Order.create!(user: @user, prize_key: "tshirt", prize_name: "Thing", coins: coins, kind: "purchase", idempotency_key: "k-#{SecureRandom.hex(4)}")
  end

  test "a normal option is valid and saved with its defaults" do
    option = build
    assert_predicate option, :valid?
    option.save!
    assert_equal [ 0, 0, true, 0 ], [ option.coins_delta, option.position, option.active, option.lock_version ]
  end

  test "the price delta is a whole number from 0 up to the most an item may cost: a surcharge, never a discount" do
    [ -1, ShopItem::COINS_MAX + 1, 1.5, "x", nil ].each { |delta| assert_not build(coins_delta: delta).valid?, delta.inspect }
    [ 0, 1, ShopItem::COINS_MAX ].each { |delta| assert build(coins_delta: delta).valid?, delta.to_s }
  end

  test "the database refuses a discount or an absurd delta" do
    db_refuses { raw_insert(coins_delta: -1) }
    db_refuses { raw_insert(coins_delta: ShopItem::COINS_MAX + 1) }
    raw_insert(coins_delta: ShopItem::COINS_MAX)
  end

  test "the key follows the same rules as a group key and never changes" do
    [ "", "Has-Caps", "has space", "a" * 41 ].each { |key| assert_not build(key: key).valid?, key.inspect }
    option = build.tap(&:save!)
    assert_raises(ActiveRecord::ReadonlyAttributeError) { option.key = "white" }
    assert_raises(ActiveRecord::ReadonlyAttributeError) { option.shop_option_group_id = make_group!("tshirt", key: "size").id }
  end

  test "a key is used once per group, and another group may reuse it" do
    build.save!
    duplicate = build(label: "Other")
    assert_not duplicate.valid?
    assert_includes duplicate.errors[:key].join, "already used"
    assert build(group: make_group!("tshirt", key: "trim", label: "Trim")).valid?
  end

  test "labels are tidied, 1 to 40 characters, with no control or bidirectional characters, and are not player text" do
    assert_not build(label: "").valid?
    assert_not build(label: "x" * 41).valid?
    assert_not build(label: "bell\u0007").valid?
    assert_not build(label: "nu\u0000l").valid?
    option = build(label: "  Jet \n black‮ ")
    option.valid?
    assert_equal "Jet black", option.label
  end

  test "labels are unique ignoring case among ACTIVE choices of a group" do
    make_option!(@group, key: "black", label: "Black")
    clash = build(key: "dark", label: "BLACK")
    assert_not clash.valid?
    ShopOption.find_by!(key: "black").update!(active: false)
    clash = build(key: "dark", label: "BLACK").tap(&:save!)
    archived = ShopOption.find_by!(key: "black")
    archived.active = true
    assert_not archived.valid?, "restoring it beside an active Black"
    assert_predicate clash, :persisted?
  end

  test "a group holds at most 20 choices, archived ones included" do
    20.times { |index| make_option!(@group, key: "o#{index}", label: "Option #{index}", active: index.odd?) }
    twenty_first = build(key: "o20", label: "Option 20")
    assert_not twenty_first.valid?
    assert_includes twenty_first.errors[:base].join, "at most 20"
  end

  test "the database holds one choice per key and one ACTIVE choice per label in a group" do
    make_option!(@group, key: "black", label: "Black")
    db_refuses(ActiveRecord::RecordNotUnique) { raw_insert(key: "black", label: "Elsewhere") }
    db_refuses(ActiveRecord::RecordNotUnique) { raw_insert(key: "dark", label: "bLaCk") }
    raw_insert(key: "dark", label: "bLaCk", active: false)
  end

  test "a choice nobody used can be deleted" do
    option = make_option!(@group, key: "black")
    assert_predicate option, :destroyable?
    assert option.destroy
    assert_not ShopOption.exists?(option.id)
  end

  test "a choice an order ever used cannot be deleted, by the model or by SQL, even once the order moved to another" do
    black = make_option!(@group, key: "black")
    red = make_option!(@group, key: "red", coins_delta: 5)
    order = order_for
    first = select!(order, red)
    assert_equal 1, red.used_count
    assert_equal 0, black.used_count

    assert_not red.destroy
    assert_includes red.errors[:base].join, "Archive it instead"
    assert_raises(ActiveRecord::RecordNotDestroyed) { red.destroy! }
    db_refuses(ActiveRecord::InvalidForeignKey) { ShopOption.connection.execute("DELETE FROM shop_options WHERE id = #{red.id}") }

    OrderOptionSelection.supersede!([ first.id ], 1)
    select!(order, black, revision: 1)
    assert_not red.reload.destroyable?, "the superseded row is still history"
    assert_equal 1, red.used_count
    assert black.reload.destroy == false
  end

  test "archiving and restoring never loses anything an order holds" do
    red = make_option!(@group, key: "red", coins_delta: 5)
    order = order_for(coins: 55)
    select!(order, red)
    red.update!(active: false)
    assert_equal [ "Red" ], order.option_lines.map(&:option_label)
    red.update!(active: true)
    assert_equal 1, red.used_count
  end

  test "two admins saving at once: the second is told, not silently merged" do
    option = make_option!(@group, key: "black")
    first = ShopOption.find(option.id)
    second = ShopOption.find(option.id)
    first.update!(coins_delta: 3)
    assert_raises(ActiveRecord::StaleObjectError) { second.update!(coins_delta: 9) }
    assert_equal 3, option.reload.coins_delta
  end

  test "a changed price shows up on the next catalogue read" do
    with_feature(:shop_options) do
      option = make_option!(@group, key: "red", coins_delta: 5)
      assert_equal [ 5 ], Prize.find("tshirt").option_groups.first.options.map(&:coins_delta)
      option.update!(coins_delta: 8)
      assert_equal [ 8 ], Prize.find("tshirt").option_groups.first.options.map(&:coins_delta)
    end
  end
end
