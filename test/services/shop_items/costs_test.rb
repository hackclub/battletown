require "test_helper"

# What shop items cost Hack Club (config/shop_costs.yml): the blend over regions, the suggested coin price and what an hour is worth.
class ShopItems::CostsTest < ActiveSupport::TestCase
  Costs = ShopItems::Costs

  def item(coins: 400, higher_value: false) = ShopItem.new(key: "thing", name: "Thing", coins: coins, tier: "shop", kind: "regular", higher_value: higher_value)

  def costs(by_region) = by_region.map { |region, cents| ShopItemCost.new(region: region.to_s, cost_cents: cents) }

  # The AULA F75 from the 2026-12-08 research: $83.81 blended, 210 coins at $4 an hour.
  AULA = { US: 7999, CA: 7999, UK: 8499, EU: 8499, AU: 7999, IN: 8799, ROW: 7999 }.freeze

  test "every country has one region: the ones listed, the four that are their own region, and ROW for the rest" do
    assert_equal %w[EU EU UK US CA AU IN ROW ROW], %w[DE pt GB US CA AU IN AE NP].map { |country| Costs.region_for(country) }
  end

  test "the blend weights each region by the calibrated share of buyers, to the nearest cent" do
    blend = Costs.blend(item, costs: costs(AULA))
    assert_equal 8381, blend.cents
    assert blend.complete?
    assert_equal %w[US CA UK EU AU IN ROW], blend.regions
  end

  test "a region with no cost is left out and the others are weighted up" do
    blend = Costs.blend(item, costs: costs(US: 10_000, IN: 20_000)) # weights 14 and 25
    assert_equal (10_000 * 14 + 20_000 * 25 + 19) / 39, blend.cents
    assert_not blend.complete?
    assert_equal [ "US", "IN" ], blend.regions
    assert_nil Costs.blend(item, costs: [])
  end

  test "the suggested price is the blend at the item's target, rounded up to a whole coin" do
    assert_equal 210, Costs.suggested_coins(item, blend: Costs.blend(item, costs: costs(AULA))), "$83.81 at $4 an hour is 209.5 coins"
    bambu = costs(US: 22_285, CA: 20_174, UK: 19_688, EU: 23_770, AU: 20_643, IN: 22_462, ROW: 29_952)
    rich = item(coins: 1102, higher_value: true)
    assert_equal 463, Costs.suggested_coins(rich, blend: Costs.blend(rich, costs: bambu)), "$231.28 at $5 an hour"
    assert_nil Costs.suggested_coins(item, blend: nil)
  end

  test "what an hour is worth at the current price, at the base rate and with every bonus" do
    aula = item(coins: 400)
    blend = Costs.blend(aula, costs: costs(AULA))
    assert_equal 210, Costs.cents_per_hour(aula, blend: blend), "$83.81 for 40 hours"
    assert_equal 315, Costs.max_cents_per_hour(aula, blend: blend), "+50% at most"
    sale = item(coins: 210)
    assert_equal 399, Costs.cents_per_hour(sale, blend: blend), "never above the $4 target once the price is the suggestion"
  end

  test "higher value is suggested above $100 blended" do
    assert_not Costs.suggests_higher_value?(Costs.blend(item, costs: costs(AULA)))
    assert Costs.suggests_higher_value?(Costs.blend(item, costs: costs(US: 10_001)))
    assert_not Costs.suggests_higher_value?(nil)
  end

  test "the config refuses a country in two regions, a region without a weight and an unknown code" do
    raw = Rails.application.config_for(:shop_costs)
    assert_raises(ArgumentError) { Costs::Config.from_hash(raw.deep_merge(countries: { UK: %w[GB DE] })) }
    assert_raises(ArgumentError) { Costs::Config.from_hash(raw.merge(weights: raw[:weights].except(:AU))) }
    assert_raises(ArgumentError) { Costs::Config.from_hash(raw.deep_merge(countries: { EU: %w[Germany] })) }
    assert_raises(ArgumentError) { Costs::Config.from_hash(raw.merge(regions: %w[US CA])) }
  end

  test "the calibrated weights add up to the 68 sticker addresses they came from" do
    assert_equal 68, Costs::Config.current.weights.values.sum
  end
end
