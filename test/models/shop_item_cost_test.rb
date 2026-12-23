require "test_helper"

class ShopItemCostTest < ActiveSupport::TestCase
  setup { @item = ShopItem.create!(key: "cost_thing", name: "Cost thing", coins: 100, tier: "shop", kind: "regular") }

  test "one row per item and region, a known region and a positive whole number of cents" do
    assert ShopItemCost.create!(shop_item: @item, region: "IN", cost_cents: 8799, store: "  aulagear.com ")
    assert_equal "aulagear.com", @item.costs.sole.store
    assert_not ShopItemCost.new(shop_item: @item, region: "IN", cost_cents: 1).valid?
    assert_not ShopItemCost.new(shop_item: @item, region: "XX", cost_cents: 1).valid?
    assert_not ShopItemCost.new(shop_item: @item, region: "US", cost_cents: 0).valid?
  end

  test "the database refuses an unknown region or a cost out of range, whatever the model says" do
    assert_raises(ActiveRecord::StatementInvalid) { ShopItemCost.new(shop_item: @item, region: "XX", cost_cents: 1).save!(validate: false) }
    assert_raises(ActiveRecord::StatementInvalid) { ShopItemCost.new(shop_item: @item, region: "US", cost_cents: 0).save!(validate: false) }
  end

  test "where an item can't be sent (the blocklist), the optional only-sent-to list, and anything for an item with nothing to post" do
    @item.update!(blocked_countries_text: "in br")
    assert_equal %w[BR IN], @item.blocked_countries
    assert @item.ships_to?("US"), "everywhere not blocked"
    assert_not @item.ships_to?("IN")
    @item.update!(blocked_countries: nil)

    assert @item.ships_to?("IN"), "no list yet: anywhere"
    @item.update!(ships_to_text: "us, ca  gb")
    assert_equal %w[CA GB US], @item.ships_to
    assert @item.ships_to?("gb")
    assert_not @item.ships_to?("IN")
    @item.update!(requires_shipping: false)
    assert @item.ships_to?("IN"), "nothing to post goes anywhere"
    @item.ships_to_text = "US ZZ"
    assert_not @item.valid?
    assert_raises(ActiveRecord::StatementInvalid) { @item.update_column(:ships_to, [ "usa" ]) }
  end
end
