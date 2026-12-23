require "test_helper"
require_relative "../../../support/shop_helper"
require_relative "../../../support/shop_options_helper"

# The strict resolver: every pick must resolve, and what it cannot resolve is refused with a message, never dropped. Runs inside the transaction
# the caller would hold (the test's own).
class Shop::Options::ResolverTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    @shop = make_options_shop!
    @flag = Flipper.enable(:shop_options)
  end

  def resolve(picks, **rest) = Shop::Options::Resolver.call(item_key: "tshirt", picks: picks, **rest)

  def refused(error, picks, message = nil, **rest)
    raised = assert_raises(error, picks.inspect) { resolve(picks, **rest) }
    assert_match(message, raised.message) if message
    raised
  end

  test "picks resolve to lines with the labels, keys and deltas read now, and one total" do
    resolution = resolve({ "colour" => "red", "size" => "l" })

    assert_equal [ [ "colour", "red" ], [ "size", "l" ] ], resolution.signature
    assert_equal [ "Red", "L" ], resolution.lines.map(&:option_label)
    assert_equal [ 5, 10 ], resolution.lines.map(&:coins_delta)
    assert_equal 15, resolution.options_total
    assert_equal 65, resolution.total_for(50)
    assert_not_predicate resolution, :empty?
  end

  test "no picks on an item whose groups are all optional is an empty resolution" do
    assert_predicate resolve({}), :empty?
    assert_predicate resolve({ "colour" => "", "size" => "" }), :empty?
    assert_equal 50, resolve({}).total_for(50)
  end

  test "it refuses to run outside a transaction, because it takes row locks" do
    stub_method(ShopOption.connection, :transaction_open?, -> { false }) do
      assert_raises(ArgumentError) { resolve({}) }
    end
  end

  test "an unknown group, an archived group and a group with nothing left to choose are refused" do
    refused(Shop::OptionGroupUnknown, { "material" => "cotton" }, /isn't offered for this item any more/)
    @shop.size.update!(active: false)
    refused(Shop::OptionGroupUnknown, { "size" => "m" })
    @shop.colour.options.each { |option| option.update!(active: false) }
    refused(Shop::OptionGroupUnknown, { "colour" => "black" })
  end

  test "an unknown option, an option of another group and an archived option are refused" do
    refused(Shop::OptionUnknown, { "colour" => "green" })
    refused(Shop::OptionUnknown, { "colour" => "m" }, /isn't offered for this item/)
    @shop.red.update!(active: false)
    refused(Shop::OptionUnavailable, { "colour" => "red" }, /\ARed isn't available any more/)
  end

  test "a required group must be chosen: missing and empty both refused, with its name" do
    @shop.size.update!(required: true)
    refused(Shop::OptionRequired, { "colour" => "red" }, /\AChoose Size\.\z/)
    refused(Shop::OptionRequired, { "size" => "" }, /Choose Size/)
    assert_equal [ [ "size", "m" ] ], resolve({ "size" => "m" }).signature
  end

  test "a group that is not offered is never required, so an emptied required group cannot make the item unbuyable" do
    @shop.size.update!(required: true)
    @shop.size.options.each { |option| option.update!(active: false) }
    assert_predicate resolve({}), :empty?
    @shop.size.update!(active: false)
    assert_predicate resolve({}), :empty?
  end

  test "a group sent for an item with no groups at all is refused" do
    assert_raises(Shop::OptionGroupUnknown) { Shop::Options::Resolver.call(item_key: "enamel_pin", picks: { "colour" => "red" }) }
    assert_predicate Shop::Options::Resolver.call(item_key: "enamel_pin", picks: {}), :empty?
  end

  test "with the flag off nothing is offered: a real pick is refused, an empty field is nothing" do
    Flipper.disable(:shop_options)
    @shop.size.update!(required: true)
    refused(Shop::OptionGroupUnknown, { "colour" => "red" })
    assert_predicate resolve({ "colour" => "" }), :empty?
    assert_predicate resolve({}), :empty?, "a required group does not block anything while the feature is off"
  end

  test "the delta is read from the locked row, so a price edit before the lock is the price charged" do
    @shop.red.update!(coins_delta: 9)
    assert_equal 9, resolve({ "colour" => "red" }).options_total
  end

  test "an option is taken FOR SHARE, in ascending id order" do
    queries = []
    callback = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] if payload[:sql].include?("FOR SHARE") }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { resolve({ "colour" => "red", "size" => "l" }) }
    assert_equal 1, queries.size
    assert_match(/ORDER BY "shop_options"."id" ASC FOR SHARE/, queries.first)
  end

  # ---- a change ----

  def held_lines(*options)
    options.map do |option|
      group = option.group
      Order::OptionLine.new(group_key: group.key, group_label: group.label, option_key: option.key, option_label: option.label, coins_delta: option.coins_delta)
    end
  end

  test "a change: a group left out stays as it is, an empty value clears an optional one, a new pick replaces" do
    held = held_lines(@shop.black, @shop.m)
    assert_equal [ [ "colour", "black" ], [ "size", "m" ] ], resolve({}, current_lines: held).signature
    assert_equal [ [ "size", "m" ] ], resolve({ "colour" => "" }, current_lines: held).signature
    assert_equal [ [ "colour", "red" ], [ "size", "m" ] ], resolve({ "colour" => "red" }, current_lines: held).signature
  end

  test "a change: a required group the order holds a pick in cannot be cleared, one it never had can stay empty" do
    @shop.colour.update!(required: true)
    refused(Shop::OptionRequired, { "colour" => "" }, nil, current_lines: held_lines(@shop.black))
    assert_predicate resolve({ "colour" => "" }, current_lines: []), :empty?
    assert_predicate resolve({}, current_lines: []), :empty?, "a group made required later is not forced on an old order"
  end

  test "a change: the pick an order holds may be kept after staff archive it, at the price it was agreed at, but another archived one may not" do
    @shop.red.update!(active: false, coins_delta: 99)
    held = [ Order::OptionLine.new(group_key: "colour", group_label: "Colour", option_key: "red", option_label: "Red", coins_delta: 5) ]

    kept = resolve({ "colour" => "red", "size" => "l" }, current_lines: held)
    assert_equal 15, kept.options_total, "Red stays at its snapshot +5, L is priced now at +10"
    assert_predicate kept.lines.find { |line| line.group_key == "colour" }, :kept?
    refused(Shop::OptionUnavailable, { "colour" => "red" }, nil, current_lines: []) # nobody else may newly choose it
  end

  test "a change: a held pick in a group staff have archived stays, and is not offered to change" do
    held = held_lines(@shop.black)
    @shop.colour.update!(active: false)
    assert_equal [ [ "colour", "black" ] ], resolve({}, current_lines: held).signature
    refused(Shop::OptionGroupUnknown, { "colour" => "red" }, nil, current_lines: held)
  end

  test "a change: a held pick whose group is gone from the catalogue is never guessed at" do
    other = [ Order::OptionLine.new(group_key: "gone", group_label: "Gone", option_key: "x", option_label: "X", coins_delta: 1) ]
    assert_raises(Shop::OptionsChanged) { resolve({}, current_lines: other) }
  end
end
