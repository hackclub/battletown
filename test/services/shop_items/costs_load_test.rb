require "test_helper"

# Loading what items cost from a file (ShopItems::CostsLoad, `bin/rails shop:costs:load`): all or nothing, audited, idempotent, and it never
# changes an existing item's price.
class ShopItems::CostsLoadTest < ActiveSupport::TestCase
  Load = ShopItems::CostsLoad

  setup do
    @tshirt = ShopItem.find_by!(key: "tshirt")
    ShopItemCost.create!(shop_item: @tshirt, region: "ROW", cost_cents: 999, store: "old")
  end

  def data(items = {}, new_items = {})
    { "items" => { "tshirt" => { "blocked" => %w[IN BR], "costs" => { "US" => 20.00, "UK" => "24.50" }, "store" => "Printify" } }.merge(items),
      "new_items" => new_items }
  end

  test "an item's costs become exactly the regions listed, with its countries and tier; its price is untouched; one audit row" do
    plan = Load.load!(data)
    assert_equal [ :update ], plan.lines.map(&:status)
    assert_equal({ "UK" => 2450, "US" => 2000 }, @tshirt.costs.reload.to_h { |cost| [ cost.region, cost.cost_cents ] }, "ROW is gone")
    assert_equal [ "Printify" ], @tshirt.costs.map(&:store).uniq
    assert_equal %w[BR IN], @tshirt.reload.blocked_countries
    assert_nil @tshirt.ships_to
    assert_equal 50, @tshirt.coins
    event = AdminAuditEvent.where(action: "shop_item_costs_updated").sole
    assert_nil event.actor_id
    assert_equal [ "US UK ROW", "shop:costs:load", "system" ], [ event.metadata["regions"], event.metadata["source"], event.metadata["by"] ]
  end

  test "loading the same file twice changes nothing the second time" do
    Load.load!(data)
    assert_equal [ :unchanged ], Load.load!(data).lines.map(&:status)
    assert_equal 1, AdminAuditEvent.where(action: "shop_item_costs_updated").count
  end

  test "a new item is added at its suggested price, in the shop, with its costs and countries" do
    plan = Load.load!(data({}, "xp_pen" => { "name" => "XP-Pen tablet", "description" => "A tablet.", "emoji" => "✏️", "ships_to" => %w[IN],
                                             "costs" => { "IN" => 32.31 }, "store" => "xp-pen.co.in" }))
    line = plan.lines.find { |row| row.key == "xp_pen" }
    assert_equal [ :create, 3231, 81 ], [ line.status, line.blend_cents, line.suggested_coins ]
    item = ShopItem.find_by!(key: "xp_pen")
    assert_equal [ 81, true, %w[IN], "regular" ], [ item.coins, item.active, item.ships_to, item.kind ]
    assert_equal [ "IN" ], item.costs.map(&:region)
    assert AdminAuditEvent.exists?(action: "shop_item_created", subject_id: item.id)
  end

  test "one bad line refuses the whole file and nothing is written" do
    bad = data("poster" => { "costs" => { "MARS" => 5 } }, "nope" => { "costs" => { "US" => 1 } }, "keychain" => { "costs" => { "US" => "about five" } },
               "sticker_pack" => { "costs" => { "US" => 3 }, "blocked" => %w[ZZ] })
    error = assert_raises(Load::Refused) { Load.load!(bad) }
    assert_match "poster: has costs for regions that don't exist: MARS", error.message
    assert_match "nope: not in the shop", error.message
    assert_match "keychain: has costs that are not dollar amounts: US", error.message
    assert_match "sticker_pack: blocked has codes that are not countries: ZZ", error.message
    assert_equal [ "ROW" ], @tshirt.costs.reload.map(&:region)
    assert_equal 0, AdminAuditEvent.count
  end

  test "84.99 in YAML is exactly 8499 cents" do
    assert_equal 8499, Load.cents(84.99)
    assert_equal 8499, Load.cents("84.99")
    assert_equal 1102, Load.cents("11.02")
    assert_nil Load.cents(-1)
    assert_nil Load.cents("1e3")
  end

  test "the 2026-12-08 file reads and refuses nothing against the live catalogue" do
    data = Load.read(Rails.root.join("config/shop_costs/2026-12-08.yml").to_s)
    YAML.load_file(Rails.root.join("db/dev/live_shop_items.yml")).fetch("items").each_with_index do |row, index|
      ShopItem.create!(key: row["key"], name: row["name"], coins: row["coins"], tier: "shop", kind: "regular", position: 200 + index)
    end
    plan = Load.plan(data)
    assert plan.ok?, plan.problems.join("\n")
    assert_equal 16, plan.lines.size
    assert_equal [ "xp_pen_deco_fun_s" ], plan.lines.select { |line| line.status == :create }.map(&:key)
  end
end
