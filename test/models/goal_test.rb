require "test_helper"
require_relative "../support/shop_options_helper"

# A player's goal with the choices it aims at (the owner, 2026-12-09: "Set as goal" lets the player pick the $100 Steam card, and the goal tracks
# it everywhere). Read from the per-request catalogue, never raising, dropping whatever no longer resolves.
class GoalTest < ActiveSupport::TestCase
  include ShopOptionsHelper
  include ShipImagesHelper

  setup { @shop = make_options_shop! }

  def goal(picks) = Goal.for(Prize.find("tshirt"), picks)

  test "no prize is no goal" do
    assert_nil Goal.for(nil, { "colour" => "red" })
  end

  test "without picks it is the item as it is: its name, price, hours and picture" do
    with_feature(:shop_options) do
      prize = Prize.find("tshirt")
      g = goal({})
      assert_equal [ prize.key, prize.name, prize.coins, prize.hours, prize.hours_text, prize.image, prize.emoji ],
                   [ g.key, g.name, g.coins, g.hours, g.hours_text, g.image, g.emoji ]
      assert_equal({}, g.picks)
      assert_equal [], g.choices
      assert_same prize, g.prize
    end
  end

  test "the price is the base plus each pick's surcharge, and the name carries the picks' labels in group order" do
    with_feature(:shop_options) do
      g = goal({ "size" => "l", "colour" => "red" })
      assert_equal 50 + 5 + 10, g.coins
      assert_equal Prize.hours_for(65), g.hours
      assert_equal "8BitDo Pro 2 (Red, L)", g.name
      assert_equal [ "Red", "L" ], g.choices
      assert_equal({ "colour" => "red", "size" => "l" }, g.picks)
      assert_equal "8BitDo Pro 2", g.item_name
    end
  end

  test "a required group nobody picked counts at its cheapest choice" do
    @shop.size.update!(required: true)
    @shop.s.update!(coins_delta: 3)
    @shop.m.update!(coins_delta: 4)
    with_feature(:shop_options) do
      assert_equal 50 + 3, goal({}).coins
      assert_equal 50 + 5 + 3, goal({ "colour" => "red" }).coins
      assert_equal 50 + 10, goal({ "size" => "l" }).coins
    end
  end

  test "picks that no longer resolve are dropped and that group counts as unpicked: an archived choice or group, a made-up key, the flag off" do
    with_feature(:shop_options) do
      @shop.red.update!(active: false)
      assert_equal({ "size" => "l" }, goal({ "colour" => "red", "size" => "l" }).picks)
      assert_equal 60, goal({ "colour" => "red", "size" => "l" }).coins
      @shop.size.update!(active: false)
      assert_equal 50, goal({ "size" => "l" }).coins
      assert_equal({}, goal({ "nope" => "l", "colour" => "teal" }).picks)
    end
    without_feature(:shop_options) do
      g = goal({ "colour" => "black" })
      assert_equal [ 50, "8BitDo Pro 2" ], [ g.coins, g.name ]
    end
  end

  test "it never raises on what is stored, whatever its shape" do
    with_feature(:shop_options) do
      [ nil, "", "red", [ "colour" ], { "colour" => 5 }, { "colour" => { "x" => "y" } }, { "Bad Key" => "red" }, { "colour" => "" } ].each do |stored|
        assert_equal 50, goal(stored).coins, stored.inspect
      end
    end
  end

  test "the picture is the first picked choice's (in group order) that has one, else the item's" do
    @shop.red.attach_image(ShipImages::Processor.call(upload_file(png_bytes(40, 40, [ 200, 30, 30 ])), config: ShopItems::Config.current))
    @shop.red.save!
    with_feature(:shop_options) do
      prize = Prize.find("tshirt")
      red = prize.option_groups.first.options.find { |option| option.key == "red" }
      assert_equal [ red.image, red.cutout_image ], [ goal({ "colour" => "red", "size" => "l" }).image, goal({ "colour" => "red" }).cutout_image ]
      assert_match %r{\A/shop/items/tshirt/options/colour/red/image}, goal({ "colour" => "red" }).image
      assert_equal [ prize.image, prize.cutout_image ], [ goal({ "colour" => "black" }).image, goal({ "colour" => "black" }).cutout_image ]
    end
  end

  test "during the sale the old total is the item's old price plus each pick's old surcharge, and it is not shown once the sale is over" do
    travel_to SaleHelper::DURING_SALE
    ShopItem.find_by!(key: "tshirt").update!(coins: 40, was_coins: 50)
    @shop.red.update!(was_coins_delta: 9)
    with_feature(:shop_options) do
      g = goal({ "colour" => "red", "size" => "l" })
      assert_equal 40 + 5 + 10, g.coins
      assert g.on_sale?
      assert_equal 50 + 9 + 10, g.was_coins
      assert_equal Prize.hours_text_for(69), g.was_hours_text
      assert_equal 50, goal({}).was_coins

      with_sale_ending(1.minute.ago) do
        assert_not goal({ "colour" => "red" }).on_sale?
        assert_nil goal({ "colour" => "red" }).was_coins
      end
    end
  end

  test "a choice on sale alone puts the goal on sale only while it is picked" do
    travel_to SaleHelper::DURING_SALE
    @shop.red.update!(was_coins_delta: 9)
    with_feature(:shop_options) do
      assert_equal 59, goal({ "colour" => "red" }).was_coins
      assert_not goal({ "colour" => "black" }).on_sale?
      assert_nil goal({}).was_coins
    end
  end
end
