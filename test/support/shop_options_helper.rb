require "test_helper"

# Builders for the shop option tests (plans/shop-options.md, 11). Plain factories, no fixtures: fixtures :all plus the foreign keys and the
# privacy table-count tests would make fixture rows here brittle. The option rows are staff data; the order's own copy is made by `select!`.
#
#   shop = make_options_shop!("tshirt")   # Colour (Black +0, Red +5) and Size (S +0, M +0, L +10) on the item
#   shop.black, shop.red, shop.m, shop.large, shop.colour, shop.size
#   order = Order.create!(...); select!(order, shop.red)
#
# A test that commits (use_transactional_tests = false) leaves these rows behind: call `delete_shop_options!` in its teardown.
module ShopOptionsHelper
  # Not called Shop: a class that includes this module would then resolve `Shop::Purchase` to this struct instead of the Shop module.
  OptionsShop = Struct.new(:item, :colour, :size, :black, :red, :s, :m, :large, keyword_init: true)

  def shop_item!(key) = key.is_a?(ShopItem) ? key : ShopItem.find_by!(key: key)

  def make_group!(item = "tshirt", key: "colour", label: nil, position: 0, required: false, active: true)
    ShopOptionGroup.create!(shop_item: shop_item!(item), key: key, label: label || key.humanize, position: position, required: required, active: active)
  end

  def make_option!(group, key:, label: nil, coins_delta: 0, position: 0, active: true)
    ShopOption.create!(group: group, key: key, label: label || key.humanize, coins_delta: coins_delta, position: position, active: active)
  end

  # Colour (optional): Black +0, Red +5. Size (optional): S +0, M +0, L +10. Pass `required: true` to make both compulsory.
  def make_options_shop!(item = "tshirt", required: false)
    colour = make_group!(item, key: "colour", label: "Colour", position: 0, required: required)
    size = make_group!(item, key: "size", label: "Size", position: 1, required: required)
    OptionsShop.new(item: shop_item!(item), colour: colour, size: size,
             black: make_option!(colour, key: "black", label: "Black", position: 0), red: make_option!(colour, key: "red", label: "Red", coins_delta: 5, position: 1),
             s: make_option!(size, key: "s", label: "S", position: 0), m: make_option!(size, key: "m", label: "M", position: 1),
             large: make_option!(size, key: "l", label: "L", coins_delta: 10, position: 2))
  end

  # The order's own copy of a choice (what Shop::Purchase writes at revision 0). `coins_delta:` keeps a delta agreed earlier.
  def select!(order, option, revision: 0, coins_delta: nil)
    OrderOptionSelection.snapshot_of(option, order: order, revision: revision, coins_delta: coins_delta).tap(&:save!)
  end

  # For tests that commit: the catalogue rows and the orders' copies, children first, so the foreign keys are satisfied.
  def delete_shop_options!
    OrderOptionSelection.connection.execute("DELETE FROM order_option_selections")
    ShopOption.delete_all
    ShopOptionGroup.delete_all
    Prize.reload!
  end
end
