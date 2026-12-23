require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

class ShopOptionGroupTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShopOptionsHelper

  setup { @user = build_user }

  def build(**attributes)
    ShopOptionGroup.new({ shop_item: shop_item!("tshirt"), key: "colour", label: "Colour" }.merge(attributes))
  end

  # Runs a statement the database should refuse; a savepoint keeps the test's transaction usable after the error.
  def db_refuses(error = ActiveRecord::StatementInvalid, &block)
    assert_raises(error) { ShopOptionGroup.transaction(requires_new: true, &block) }
  end

  # Past the model and past `normalizes` (insert_all would tidy the label too): only the database can say no.
  def raw_insert(**columns)
    row = { shop_item_id: shop_item!("tshirt").id, shop_item_kind: "regular", key: "colour", label: "Colour", position: 0, required: false, active: true,
            lock_version: 0, created_at: Time.current, updated_at: Time.current }.merge(columns)
    quoted = row.values.map { |value| ShopOptionGroup.connection.quote(value) }.join(", ")
    ShopOptionGroup.connection.execute("INSERT INTO shop_option_groups (#{row.keys.join(', ')}) VALUES (#{quoted})")
  end

  def order_for(prize_key = "tshirt", coins: 50)
    Order.create!(user: @user, prize_key: prize_key, prize_name: "Thing", coins: coins, kind: "purchase", idempotency_key: "k-#{SecureRandom.hex(4)}")
  end

  test "a normal group is valid and saved with its defaults" do
    group = build
    assert_predicate group, :valid?
    group.save!
    assert_equal [ 0, false, true, 0, "regular" ], [ group.position, group.required, group.active, group.lock_version, group.shop_item_kind ]
  end

  test "the key is lowercase letters, digits and underscores, 1 to 40" do
    [ "", "Has-Caps", "has space", "dash-ed", "ünï", "a" * 41, "semi;colon" ].each { |key| assert_not build(key: key).valid?, "#{key.inspect} must be refused" }
    [ "a", "a_1", "z" * 40, "0" ].each { |key| assert build(key: key).valid?, key }
  end

  test "a key is used once per item, but another item may use it again" do
    build.save!
    duplicate = build(label: "Other")
    assert_not duplicate.valid?
    assert_includes duplicate.errors[:key].join, "already used"
    assert build(shop_item: shop_item!("keychain")).valid?
  end

  test "the key, the item and the kind never change" do
    group = make_group!
    assert_raises(ActiveRecord::ReadonlyAttributeError) { group.key = "other" }
    assert_raises(ActiveRecord::ReadonlyAttributeError) { group.shop_item_id = shop_item!("keychain").id }
    assert_raises(ActiveRecord::ReadonlyAttributeError) { group.shop_item_kind = "free_signup" }
  end

  test "the label is required, at most 40 characters, and tidied" do
    assert_not build(label: "").valid?
    assert_not build(label: "   ").valid?
    assert_not build(label: "n" * 41).valid?
    assert build(label: "n" * 40).valid?
    group = build(label: "  T-shirt \n  colour ")
    group.valid?
    assert_equal "T-shirt colour", group.label
  end

  test "control characters are refused and bidirectional controls are stripped" do
    assert_not build(label: "Col\u0007our").valid?
    assert_not build(label: "Col\u0000our").valid?
    assert_not build(label: "Col\u0090our").valid?
    group = build(label: "Colour‮ gnp.exe⁩‏")
    assert group.valid?
    assert_equal "Colour gnp.exe", group.label

    emoji = build(label: "Team 👨‍👩")
    assert emoji.valid?, "a zero-width joiner inside an emoji is a normal character, not a control"
  end

  test "a label is stored in NFC and invalid bytes are dropped rather than raising" do
    assert_equal "Café", build(label: "Café").tap(&:valid?).label
    assert_equal "Colour", build(label: "Col\xFFour".dup.force_encoding("UTF-8")).tap(&:valid?).label
  end

  test "labels are unique ignoring case among ACTIVE groups of an item only" do
    make_group!("tshirt", key: "colour", label: "Colour")
    clash = build(key: "other", label: "colour")
    assert_not clash.valid?
    assert_includes clash.errors[:label].join, "already used"
    assert build(key: "other", label: "colour", shop_item: shop_item!("keychain")).valid?, "another item may say Colour too"

    ShopOptionGroup.find_by!(key: "colour").update!(active: false)
    assert build(key: "other", label: "Colour").save, "an archived group does not block its label"
    archived = ShopOptionGroup.find_by!(key: "colour")
    archived.active = true
    assert_not archived.valid?, "restoring it while another is active would show two of the same name"
  end

  test "position is a whole number from 0 to 100000" do
    [ -1, 100_001, 1.5, "x" ].each { |position| assert_not build(position: position).valid?, position.inspect }
    [ 0, 100_000 ].each { |position| assert build(position: position).valid? }
  end

  test "required and active are real booleans" do
    assert_not build(required: nil).valid?
    assert_not build(active: nil).valid?
  end

  test "an item holds at most 6 groups, archived ones included" do
    6.times { |index| make_group!("tshirt", key: "g#{index}", label: "Group #{index}", active: index.odd?) }
    seventh = build(key: "g6", label: "Group 6")
    assert_not seventh.valid?
    assert_includes seventh.errors[:base].join, "at most 6"
    assert build(shop_item: shop_item!("keychain")).valid?
  end

  test "the free sticker has no options: the model and the database both say no" do
    sticker = shop_item!("signup_sticker")
    group = build(shop_item: sticker)
    assert_not group.valid?
    assert_includes group.errors[:base].join, "free sticker"

    db_refuses(ActiveRecord::CheckViolation) { raw_insert(shop_item_id: sticker.id, shop_item_kind: "free_signup") }
    # Claiming to be a regular item does not help: the composite key ties the kind to the item's own.
    db_refuses(ActiveRecord::InvalidForeignKey) { raw_insert(shop_item_id: sticker.id, shop_item_kind: "regular") }
  end

  test "the database refuses a bad key, a bad label and a position out of range" do
    [ { key: "Bad Key" }, { key: "" }, { label: "" }, { label: "   " }, { label: "tab\there" }, { label: "bell\u0007" }, { position: -1 }, { position: 100_001 } ].each do |bad|
      db_refuses(ActiveRecord::StatementInvalid) { raw_insert(**bad) }
    end
    db_refuses(ActiveRecord::StatementInvalid) { raw_insert(label: "x" * 41) }
    raw_insert
  end

  test "the database holds one group per key and one ACTIVE group per label (any case) in an item" do
    make_group!("tshirt", key: "colour", label: "Colour")
    db_refuses(ActiveRecord::RecordNotUnique) { raw_insert(key: "colour", label: "Elsewhere") }
    db_refuses(ActiveRecord::RecordNotUnique) { raw_insert(key: "other", label: "COLOUR") }
    raw_insert(key: "other", label: "COLOUR", active: false)
  end

  test "an item is never deleted out from under its groups" do
    make_group!
    db_refuses(ActiveRecord::InvalidForeignKey) { ShopItem.connection.execute("DELETE FROM shop_items WHERE key = 'tshirt'") }
  end

  test "a group nobody used can be deleted, with its choices" do
    shop = make_options_shop!
    assert_predicate shop.colour, :destroyable?
    options_before = ShopOption.count
    assert shop.colour.destroy
    assert_equal options_before - 2, ShopOption.count, "Black and Red went with it"
    assert_not ShopOptionGroup.exists?(shop.colour.id)
    assert ShopOptionGroup.exists?(shop.size.id)
  end

  test "a group an order ever used cannot be deleted, even after the order moved on" do
    shop = make_options_shop!
    order = order_for
    selection = select!(order, shop.red)
    assert_not shop.colour.destroyable?
    assert_equal 1, shop.colour.used_count
    assert_not shop.colour.destroy
    assert_includes shop.colour.errors[:base].join, "Archive it instead"
    assert_raises(ActiveRecord::RecordNotDestroyed) { shop.colour.destroy! }
    assert_equal 2, shop.colour.options.count, "nothing was lost by the refused delete"

    # A change replaced that pick: the old row still references the option, so the group is still in use.
    OrderOptionSelection.supersede!([ selection.id ], 1)
    select!(order, shop.black, revision: 1)
    assert_not shop.colour.reload.destroyable?

    # And the database says the same to anyone who skips the model.
    db_refuses(ActiveRecord::InvalidForeignKey) { ShopOptionGroup.connection.execute("DELETE FROM shop_option_groups WHERE id = #{shop.colour.id}") }
  end

  test "a group with choices cannot be deleted by SQL while its options exist" do
    shop = make_options_shop!
    db_refuses(ActiveRecord::InvalidForeignKey) { ShopOptionGroup.connection.execute("DELETE FROM shop_option_groups WHERE id = #{shop.size.id}") }
  end

  test "it is offered only when active and holding an active choice" do
    shop = make_options_shop!
    assert_predicate shop.colour, :offered?
    shop.black.update!(active: false)
    assert_predicate shop.colour.reload, :offered?, "Red is still there"
    shop.red.update!(active: false)
    assert_not_predicate shop.colour.reload, :offered?
    shop.size.update!(active: false)
    assert_not_predicate shop.size.reload, :offered?
  end

  test "two admins saving at once: the second is told, not silently merged" do
    group = make_group!
    first = ShopOptionGroup.find(group.id)
    second = ShopOptionGroup.find(group.id)
    first.update!(label: "Colours")
    assert_raises(ActiveRecord::StaleObjectError) { second.update!(label: "Shades") }
    assert_equal "Colours", group.reload.label
    assert_equal 1, group.lock_version
  end

  test "changing a group drops the catalogue copy the page would otherwise reuse" do
    with_feature(:shop_options) do
      group = make_group!
      assert_equal [ "Colour" ], Prize.find("tshirt").option_groups.map(&:label)
      group.update!(label: "Shade")
      assert_equal [ "Shade" ], Prize.find("tshirt").option_groups.map(&:label)
    end
  end
end
