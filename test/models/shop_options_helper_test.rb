require "test_helper"
require_relative "../support/shop_options_helper"

# The helper is included into other packages' tests, which call Shop::Purchase and friends: nothing it defines may shadow the Shop module.
class ShopOptionsHelperTest < ActiveSupport::TestCase
  include ShopOptionsHelper

  test "including the helper leaves the Shop module and its services resolvable" do
    assert_same ::Shop, Shop
    assert_same ::Shop::Purchase, Shop::Purchase
  end

  test "the factory returns the item, both groups and every option" do
    shop = make_options_shop!
    assert_equal %w[colour size], [ shop.colour, shop.size ].map(&:key)
    assert_equal %w[black red s m l], [ shop.black, shop.red, shop.s, shop.m, shop.large ].map(&:key)
    assert_equal [ 0, 5, 0, 0, 10 ], [ shop.black, shop.red, shop.s, shop.m, shop.large ].map(&:coins_delta)
  end
end
