require "test_helper"
require_relative "../../support/shop_options_helper"

# Option groups as the Prize facade hands them out: lazy, frozen, per request, behind the `shop_options` flag, and never part of the price
# the rest of the app reads.
class ShopItemsCatalogueOptionsTest < ActiveSupport::TestCase
  include ShopOptionsHelper

  def queries
    count = 0
    callback = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    count
  end

  # Options added no member. The members added since, `ships_to` and `blocked_countries` (where an item can and can't be sent) and the sale's `was_coins`, default to
  # nil, so a Prize.new caller that passes neither is untouched too.
  test "options add no member to Prize, and ships_to and was_coins default to nil, so every Prize.new caller is untouched" do
    assert_equal %i[key name description coins emoji image tier free_signup active position requires_shipping cutout_image ships_to was_coins blocked_countries kind], Prize.members
    prize = Prize.new(key: "x", name: "X", description: "", coins: 10, emoji: nil, image: nil, tier: "shop", free_signup: false)
    assert_nil prize.ships_to
    assert_nil prize.was_coins
    assert_nil prize.blocked_countries
  end

  test "an item with no groups has none, whatever the flag" do
    with_feature(:shop_options) do
      prize = Prize.find("tshirt")
      assert_equal [], prize.option_groups
      assert_equal [], prize.active_option_groups
      assert_not prize.options?
      assert_not prize.price_varies?
    end
  end

  test "the flag decides: off, players are offered nothing and nothing is read" do
    make_options_shop!
    without_feature(:shop_options) do
      Prize.reload!
      prize = Prize.find("tshirt")
      assert_equal 0, queries { assert_equal [], prize.option_groups }
      assert_not prize.options?
    end
    with_feature(:shop_options) do
      assert Prize.find("tshirt").options?
    end
  end

  test "groups come as frozen values in staff order, with their choices in staff order, archived ones included in option_groups" do
    shop = make_options_shop!
    shop.colour.update!(position: 9)
    shop.size.update!(position: 2)
    shop.red.update!(active: false)
    with_feature(:shop_options) do
      groups = Prize.find("tshirt").option_groups
      assert_equal %w[size colour], groups.map(&:key)
      assert_predicate groups, :frozen?
      group = groups.last
      assert_instance_of PrizeOptionGroup, group
      assert_equal [ shop.colour.id, "Colour", false, true, 9 ], [ group.id, group.label, group.required, group.active, group.position ]
      assert_equal %w[black red], group.options.map(&:key)
      assert_instance_of PrizeOption, group.options.first
      assert_equal [ true, false ], group.options.map(&:active)
      assert_predicate group.options, :frozen?
      assert_raises(FrozenError) { group.options << 1 }
      assert_raises(NoMethodError) { group.label = "x" }
    end
  end

  test "each choice carries its old surcharge for a sale and a picture path only when it has a picture, never its extra cost (staff only)" do
    travel_to SaleHelper::DURING_SALE
    shop = make_options_shop!
    shop.red.update!(extra_cost_cents: 1500, was_coins_delta: 8)
    with_feature(:shop_options) do
      black, red = Prize.find("tshirt").option_groups.first.options
      assert_equal [ 8, true ], [ red.was_coins_delta, red.on_sale? ]
      assert_equal [ nil, false ], [ black.was_coins_delta, black.on_sale? ]
      assert_equal [ nil, nil, false ], [ red.image, red.cutout_image, red.image? ]
      assert_not_includes red.to_h.keys, :extra_cost_cents, "the players' copy of a choice never holds what it costs Hack Club"
      assert_not_includes red.to_h.values, 1500
    end
    option = PrizeOption.new(id: 1, key: "a", label: "A", coins_delta: 0, active: true, position: 0)
    assert_equal [ nil, nil, nil ], [ option.image, option.cutout_image, option.was_coins_delta ], "the new members default, so a caller that passes none is untouched"
  end

  test "players are offered active groups that still have an active choice, holding only the active choices" do
    shop = make_options_shop!
    shop.red.update!(active: false)
    shop.size.update!(required: true)
    shop.s.update!(active: false)
    shop.m.update!(active: false)
    shop.large.update!(active: false)
    with_feature(:shop_options) do
      prize = Prize.find("tshirt")
      assert_equal %w[colour], prize.active_option_groups.map(&:key), "Size has nothing left to pick, so it is not offered (and a required one never blocks the item)"
      assert_equal %w[black], prize.active_option_groups.first.options.map(&:key)
      assert_equal %w[colour size], prize.option_groups.map(&:key), "the full list still holds it"
      assert prize.options?
    end
  end

  test "an archived group is not offered" do
    shop = make_options_shop!
    shop.size.update!(active: false)
    with_feature(:shop_options) { assert_equal %w[colour], Prize.find("tshirt").active_option_groups.map(&:key) }
  end

  test "price_varies? is about the choices on offer, and the base price is untouched" do
    shop = make_options_shop!
    with_feature(:shop_options) do
      prize = Prize.find("tshirt")
      assert_predicate prize, :price_varies?
      assert_equal 50, prize.coins, "the item's own price is what the shop grid, landing, onboarding and the pace chart use"
      assert_equal Prize.hours_for(50), prize.hours
      shop.red.update!(active: false)
      shop.large.update!(active: false)
      assert_not Prize.find("tshirt").price_varies?
      shop.red.update!(active: true, coins_delta: 0)
      assert_not Prize.find("tshirt").price_varies?, "a free choice does not make a price a from-price"
    end
  end

  test "the groups load once per request, two queries, and only when asked" do
    make_options_shop!
    with_feature(:shop_options) do
      Prize.reload!
      Prize.find("tshirt") # the catalogue itself
      assert_equal 2, queries { Prize.find("tshirt").option_groups }
      assert_equal 0, queries { 3.times { Prize.find("tshirt").option_groups; Prize.find("keychain").option_groups } }
    end
  end

  test "reading the catalogue alone never asks for options" do
    make_options_shop!
    with_feature(:shop_options) do
      Prize.reload!
      Prize.all
      assert_equal 0, queries { Prize.paid; Prize.free_signup; Prize.find("tshirt").hours_text }
    end
  end

  test "a change drops the copy, so the next read is fresh" do
    shop = make_options_shop!
    with_feature(:shop_options) do
      assert_equal [ "Black", "Red" ], Prize.find("tshirt").option_groups.first.options.map(&:label)
      shop.red.update!(label: "Crimson")
      assert_equal [ "Black", "Crimson" ], Prize.find("tshirt").option_groups.first.options.map(&:label)
      make_option!(shop.colour, key: "blue", position: 5)
      assert_equal 3, Prize.find("tshirt").option_groups.first.options.size
    end
  end

  test "an item the table does not hold (the YAML fallback) has none" do
    make_options_shop!
    with_feature(:shop_options) do
      assert_equal [], ShopItems::Catalogue.option_groups_for("not_an_item")
      assert_equal [], ShopItems::Catalogue.option_groups_for(nil)
      assert_equal [], Prize.new(key: "yaml_only", name: "X", description: "", coins: 10, emoji: nil, image: nil, tier: "shop", free_signup: false).option_groups
    end
  end

  test "the groups of one item never show up on another" do
    make_options_shop!("tshirt")
    make_group!("keychain", key: "finish", label: "Finish").then { |group| make_option!(group, key: "matte") }
    with_feature(:shop_options) do
      assert_equal %w[colour size], Prize.find("tshirt").option_groups.map(&:key)
      assert_equal %w[finish], Prize.find("keychain").option_groups.map(&:key)
      assert_equal [], Prize.find("sticker_pack").option_groups
    end
  end

  test "the free sticker is never offered options, even if a group were forced in" do
    with_feature(:shop_options) do
      assert_equal [], Prize.free_signup.option_groups
      assert_equal [], Prize.find("signup_sticker").option_groups
    end
  end

  test "the flag is registered, off, with a label" do
    assert_equal "Shop item options", Features::KNOWN[:shop_options]
    assert_not Features.enabled?(:shop_options)
  end
end
