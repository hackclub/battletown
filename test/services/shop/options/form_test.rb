require "test_helper"
require_relative "../../../support/shop_helper"
require_relative "../../../support/shop_options_helper"

# The view-model the pages render. It reads the per-request catalogue, so it is for rendering only; these tests fix what it shows and that its total is
# the same sum the purchase charges.
class Shop::Options::FormTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    @shop = make_options_shop!
    @user = verified!(build_user)
    give_coins(@user, 500)
    Flipper.enable(:shop_options)
  end

  def item_form(picks = {}) = Shop::Options::Form.for_item(Prize.find("tshirt"), picks: picks)

  def group(form, key) = form.groups.find { |candidate| candidate.key == key }

  test "an item form lists the offered groups in staff order with field names, ids and the price in words" do
    form = item_form
    colour = group(form, "colour")

    assert form.offered?
    assert_equal %w[colour size], form.groups.map(&:key)
    assert_equal [ "options[colour]", "shop-option-colour-legend", false ], [ colour.field_name, colour.legend_id, colour.required? ]
    assert_equal [ [ "Black", nil ], [ "Red", "+5 coins" ] ], colour.options.map { |option| [ option.label, option.price_text ] }
    assert_equal "+10 coins", group(form, "size").options.last.price_text
    assert_equal "shop-option-colour-red", colour.options.last.input_id
    assert_equal [ 50, 50, 0, 0 ], [ form.base_coins, form.total, form.difference, form.revision ]
    assert_not form.changed?
  end

  test "the price text is singular for one coin" do
    @shop.red.update!(coins_delta: 1)
    assert_equal "+1 coin", group(item_form, "colour").options.last.price_text
  end

  test "picks preselect, and the total is the base plus the chosen deltas" do
    form = item_form({ "colour" => "red", "size" => "l" })

    assert_equal %w[red l], form.groups.map(&:selected_key)
    assert_equal [ true ], group(form, "colour").options.select(&:selected?).map { |option| option.key == "red" }
    assert_equal 65, form.total
    assert_predicate form, :changed?
  end

  test "picks that do not resolve are ignored: unknown, archived and another group's option" do
    @shop.red.update!(active: false)
    form = item_form({ "colour" => "red", "size" => "nonsense" })
    assert_equal [ nil, nil ], form.groups.map(&:selected_key)
    assert_equal 50, form.total
    assert_equal [ nil, nil ], item_form({ "colour" => "m", "material" => "x" }).groups.map(&:selected_key)
  end

  test "archived options and groups, and groups with nothing to choose, are not shown on the item page" do
    @shop.red.update!(active: false)
    @shop.size.update!(active: false)
    form = item_form
    assert_equal %w[colour], form.groups.map(&:key)
    assert_equal %w[black], group(form, "colour").options.map(&:key)
  end

  test "an item with no groups, or with the flag off, offers nothing" do
    assert_not Shop::Options::Form.for_item(Prize.find("enamel_pin")).offered?
    Flipper.disable(:shop_options)
    form = item_form({ "colour" => "red" })
    assert_not form.offered?
    assert_equal 50, form.total
  end

  test "a malformed set of picks raises the friendly error, so the page can ignore it deliberately" do
    assert_raises(Shop::OptionsMalformed) { item_form({ "colour" => [ "red" ] }) }
  end

  test "the item form's total is exactly what the purchase charges" do
    [ {}, { "colour" => "red" }, { "colour" => "red", "size" => "l" }, { "size" => "l" } ].each_with_index do |picks, index|
      order = Shop::Purchase.call(user: @user, prize_key: "tshirt", idempotency_key: "f#{index}", options: picks)
      assert_equal item_form(picks).total, order.coins, picks.inspect
    end
  end

  # ---- an order ----

  def placed(picks) = Shop::Purchase.call(user: @user, prize_key: "tshirt", idempotency_key: SecureRandom.hex(6), options: picks)

  test "an order form starts on the order's own picks, with the total, difference and revision" do
    order = placed({ "colour" => "red" })
    form = Shop::Options::Form.for_order(order)

    assert_equal [ "red", nil ], form.groups.map(&:selected_key)
    assert_equal [ 50, 55, 0, 0 ], [ form.base_coins, form.total, form.difference, form.revision ]
    assert_not form.changed?
  end

  test "a changed state shows the difference; a group left out stays as the order has it" do
    order = placed({ "colour" => "red" })
    form = Shop::Options::Form.for_order(order, picks: { "size" => "l" })

    assert_equal %w[red l], form.groups.map(&:selected_key)
    assert_equal [ 65, 10 ], [ form.total, form.difference ]
    assert_predicate form, :changed?
    cheaper = Shop::Options::Form.for_order(order, picks: { "colour" => "black" })
    assert_equal [ 50, -5 ], [ cheaper.total, cheaper.difference ]
    cleared = Shop::Options::Form.for_order(order, picks: { "colour" => "" })
    assert_equal [ 50, -5, nil ], [ cleared.total, cleared.difference, cleared.groups.first.selected_key ]
  end

  test "a held pick keeps the price it was agreed at, and shows as retired when archived, but is still the checked choice" do
    order = placed({ "colour" => "red" })
    @shop.red.update!(coins_delta: 40)
    @shop.red.update!(active: false)
    form = Shop::Options::Form.for_order(order)
    red = group(form, "colour").options.find { |option| option.key == "red" }

    assert_equal [ true, true, 5, "+5 coins" ], [ red.retired?, red.selected?, red.coins_delta, red.price_text ]
    assert_equal 55, form.total
    assert_equal 0, form.difference
    assert_equal %w[black red], group(form, "colour").options.map(&:key), "other archived options are not offered"
  end

  test "a held pick in a group that is no longer offered is not shown but is still counted" do
    order = placed({ "colour" => "red", "size" => "l" })
    @shop.size.update!(active: false)
    form = Shop::Options::Form.for_order(order)

    assert_equal %w[colour], form.groups.map(&:key)
    assert_equal 65, form.total
    assert_not form.changed?
  end

  test "an order from before options has no picks and total equals its coins" do
    legacy = Order.create!(user: @user, prize_key: "tshirt", prize_name: "8BitDo Pro 2", coins: 50, kind: "purchase", idempotency_key: "legacy")
    form = Shop::Options::Form.for_order(legacy)
    assert_equal [ 50, 50, 0, [ nil, nil ] ], [ form.base_coins, form.total, form.difference, form.groups.map(&:selected_key) ]
  end

  test "an order's total follows the order's own base, not the item's price now" do
    order = placed({ "colour" => "red" })
    ShopItem.find_by!(key: "tshirt").update!(coins: 90)
    assert_equal 55, Shop::Options::Form.for_order(order, picks: { "colour" => "red" }).total
  end

  test "labels are plain strings: markup in a label is data for the view to escape, never html_safe" do
    @shop.red.update!(label: "<img src=x onerror=alert(1)>")
    label = group(item_form, "colour").options.last.label
    assert_equal "<img src=x onerror=alert(1)>", label
    assert_not_predicate label, :html_safe?
  end
end
