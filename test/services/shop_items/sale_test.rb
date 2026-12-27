require "test_helper"
require_relative "../../support/shop_helper"
require_relative "../../support/shop_options_helper"

class ShopItemsSaleTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShopOptionsHelper

  def row(key, from, to) = { key: key, from: from, to: to }

  def list = [ row("tshirt", 50, 32), row("poster", 40, 25) ]

  test "the plan lists each item with its price now and after, and writes nothing" do
    plan = ShopItems::Sale.plan_start(list)

    assert_predicate plan, :ok?
    assert_equal [ [ "tshirt", 50, nil, 32, 50, :change ], [ "poster", 40, nil, 25, 40, :change ] ],
                 plan.lines.map { |line| [ line.key, line.coins, line.was_coins, line.new_coins, line.new_was_coins, line.status ] }
    assert_equal [ 50, nil ], shop_items(:tshirt).reload.values_at(:coins, :was_coins)
    assert_equal 0, AdminAuditEvent.count
  end

  test "starting puts every item on sale and writes the same audit row as a staff edit, by the system" do
    lock_before = shop_items(:tshirt).lock_version

    ShopItems::Sale.start!(list)

    tshirt = shop_items(:tshirt).reload
    assert_equal [ 32, 50 ], [ tshirt.coins, tshirt.was_coins ]
    assert_equal [ 25, 40 ], shop_items(:poster).reload.values_at(:coins, :was_coins)
    assert_equal lock_before + 1, tshirt.lock_version, "a staff member with the form open is told someone else changed it"
    assert_equal [ 32, 50 ], Prize.find("tshirt").then { |prize| [ prize.coins, prize.was_coins ] }

    events = AdminAuditEvent.where(subject_type: "ShopItem").order(:id)
    assert_equal [ "shop_item_updated" ] * 2, events.map(&:action)
    assert_equal [ nil, nil ], events.map(&:actor_id)
    assert_equal({ "changed" => "coins was_coins", "coins_before" => 50, "coins_after" => 32, "was_coins_before" => nil, "was_coins_after" => 50,
                   "source" => "shop:sale:apply", "by" => "system" }, events.first.metadata)
    assert_equal tshirt.id, events.first.subject_id
  end

  test "running the same list again changes nothing" do
    ShopItems::Sale.start!(list)

    plan = ShopItems::Sale.start!(list)

    assert_equal [ :unchanged, :unchanged ], plan.lines.map(&:status)
    assert_equal [ 32, 50 ], shop_items(:tshirt).reload.values_at(:coins, :was_coins)
    assert_equal 2, AdminAuditEvent.count
  end

  test "one bad line refuses the whole list, and every reason is given" do
    shop_items(:keychain).update!(active: false)
    bad = list + [ row("nope", 10, 5), row("keychain", 30, 20), row("signup_sticker", 0, 0), row("enamel_pin", 40, 40),
                   row("enamel_pin", 40, 30), row("orpheus_plushie", 60, 70), row("headphones", 400, 200), row("mechanical_keyboard", 300, 0),
                   row("custom_sticker", 10, 5.5) ]

    error = assert_raises(ShopItems::Sale::Refused) { ShopItems::Sale.start!(bad) }

    assert_equal [ "nope: not in the shop (no item has this key)", "keychain: is archived", "signup_sticker: is the free signup item, which is never on sale",
                   "enamel_pin: the sale price 40 is not below the price 40", "enamel_pin: listed more than once",
                   "orpheus_plushie: the sale price 70 is not below the price 60", "headphones: costs 500 now, not 400: the list is out of date",
                   "mechanical_keyboard: the sale price 0 must be more than 0", "custom_sticker: `from` and `to` must be whole numbers of coins" ],
                 error.message.lines.map(&:chomp)
    assert_equal [ 50, nil ], shop_items(:tshirt).reload.values_at(:coins, :was_coins), "the good lines are not applied either"
    assert_equal 0, AdminAuditEvent.count
  end

  test "an item already on sale at other prices is refused: a sale never stacks on a sale" do
    shop_items(:tshirt).update!(coins: 40, was_coins: 50)

    plan = ShopItems::Sale.plan_start([ row("tshirt", 40, 30) ])

    assert_equal [ "tshirt: is already on sale (40, was 50): end that sale first" ], plan.problems
  end

  test "an empty list or a missing or malformed file is refused" do
    assert_equal [ "The list has no items" ], ShopItems::Sale.plan_start([]).problems
    assert_raises(ShopItems::Sale::Refused) { ShopItems::Sale.read(nil) }
    assert_raises(ShopItems::Sale::Refused) { ShopItems::Sale.read(Rails.root.join("config/shop_sales/missing.yml").to_s) }
    Tempfile.create([ "sale", ".yml" ]) do |file|
      file.write("items: { tshirt: 30 }\n")
      file.flush
      assert_raises(ShopItems::Sale::Refused) { ShopItems::Sale.read(file.path) }
      file.rewind
      file.write("items: [ {key: tshirt\n")
      file.flush
      assert_raises(ShopItems::Sale::Refused) { ShopItems::Sale.read(file.path) }
    end
  end

  test "ending puts every item on sale back to its old price, audited, and leaves the others alone" do
    ShopItems::Sale.start!(list)
    shop_items(:poster).update!(active: false) # archived during the sale: still put back

    plan = ShopItems::Sale.end!

    assert_equal %w[tshirt poster].sort, plan.lines.map(&:key).sort
    assert_equal [ 50, nil ], shop_items(:tshirt).reload.values_at(:coins, :was_coins)
    assert_equal [ 40, nil ], shop_items(:poster).reload.values_at(:coins, :was_coins)
    assert_equal [ 30, nil ], shop_items(:keychain).reload.values_at(:coins, :was_coins)
    ended = AdminAuditEvent.where(action: "shop_item_updated", subject_id: shop_items(:tshirt).id).order(:id).last
    assert_equal({ "changed" => "coins was_coins", "coins_before" => 32, "coins_after" => 50, "was_coins_before" => 50, "was_coins_after" => nil,
                   "source" => "shop:sale:end", "by" => "system" }, ended.metadata)
    assert_empty ShopItems::Sale.end!.lines, "nothing is on sale any more"
  end

  test "a sale changes what a new order costs, never an order already made or what a refund gives back" do
    buyer = verified!(users(:new_user))
    buyer.update_columns(onboarded_at: Time.current, onboarding_step: 4)
    give_coins(buyer, 200)
    before = buy(buyer, "tshirt")

    ShopItems::Sale.start!(list)
    during = buy(buyer, "tshirt")

    assert_equal [ 50, 50 ], [ before.reload.coins, before.base_coins ]
    assert_equal [ 32, 32 ], [ during.coins, during.base_coins ]
    assert_equal 200 - 50 - 32, Coins::Balance.total(buyer)

    ShopItems::Sale.end!
    Shop::Cancel.call(order: during, by: buyer)
    assert_equal 200 - 50, Coins::Balance.total(buyer), "the refund is what was paid in the sale, not the price after it"
  end

  # The December 2026 list: every live item at the price it had in production, and each sale price the one the cost file suggests (the blended
  # cost at $4 an approved hour, $5 for higher-value items, rounded up), so the two files can't drift apart.
  test "the December 2026 price list is the live prices, cut to what the 2026-12-08 costs suggest" do
    sale = ShopItems::Sale.read(Rails.root.join("config/shop_sales/2026-12.yml").to_s)
    live = YAML.load_file(Rails.root.join("db/dev/live_shop_items.yml")).fetch("items").to_h { |item| [ item["key"], item["coins"] ] }
    assert_equal live.keys.sort, sale.map { |line| line[:key] }.sort, "every live item, once, and nothing else"

    live.each_with_index do |(key, coins), index|
      ShopItem.create!(key: key, name: key.tr("_", " "), coins: coins, tier: "shop", kind: "regular", position: 100 + index,
                       requires_shipping: !key.match?(/grant|credits|domain|gift_card/))
    end
    ShopItems::CostsLoad.load!(ShopItems::CostsLoad.read(Rails.root.join("config/shop_costs/2026-12-08.yml").to_s))
    sale.each do |line|
      assert_equal live.fetch(line[:key]), line[:from], line[:key]
      assert_equal ShopItems::Costs.suggested_coins(ShopItem.find_by!(key: line[:key])), line[:to], line[:key]
    end
    assert_equal 25, sale.find { |line| line[:key] == "framework_grant" }[:to]
    assert_equal 463, sale.find { |line| line[:key] == "bambu_a1_mini" }[:to]
  end

  # --- choices on sale (an item line's `options:`) ---

  def option_row(key, options, from: nil, to: nil) = { key: key, from: from, to: to, options: options }

  def choice(group, option, from, to) = { group: group, option: option, from: from, to: to }

  test "a line can put the item's choices on sale with it, or only its choices, and the audit row is the staff edit's" do
    travel_to SaleHelper::DURING_SALE
    shop = make_options_shop!
    list = [ option_row("tshirt", [ choice("colour", "red", 5, 3), choice("size", "l", 10, 0) ], from: 50, to: 32) ]

    plan = ShopItems::Sale.start!(list)

    assert_equal [ [ "colour", "red", 5, nil, 3, 5, :change ], [ "size", "l", 10, nil, 0, 10, :change ] ],
                 plan.lines.sole.options.map { |line| [ line.group_key, line.option_key, line.coins_delta, line.was_coins_delta, line.new_coins_delta, line.new_was_coins_delta, line.status ] }
    assert_equal 3, plan.changes
    assert_equal [ 3, 5 ], shop.red.reload.values_at(:coins_delta, :was_coins_delta)
    assert_equal [ 0, 10 ], shop.large.reload.values_at(:coins_delta, :was_coins_delta)
    assert_equal [ 32, 50 ], shop_items(:tshirt).reload.values_at(:coins, :was_coins)
    row = AdminAuditEvent.where(action: "shop_option_updated", subject_id: shop.red.id).sole
    assert_nil row.actor_id
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "colour", "option_key" => "red", "changed" => "coins_delta was_coins_delta", "coins_before" => 5,
                   "coins_after" => 3, "was_coins_delta_before" => nil, "was_coins_delta_after" => 5, "source" => "shop:sale:apply", "by" => "system" }, row.metadata)
    assert_empty AdminAudit::Metadata.problems(row.metadata)
    with_feature(:shop_options) { assert Prize.find("tshirt").option_groups.first.options.find { |option| option.key == "red" }.on_sale? }

    again = ShopItems::Sale.start!(list)
    assert_equal 0, again.changes, "the same list twice changes nothing"

    only = ShopItems::Sale.start!([ option_row("tshirt", [ choice("colour", "red", 5, 3) ]) ])
    assert_equal :unchanged, only.lines.sole.status, "a line with only choices leaves the item's own price alone"
  end

  test "a choice the item does not have, an archived one, a bad or out-of-date price, or a sale on a sale refuses the whole list" do
    shop = make_options_shop!
    shop.m.update!(active: false)
    shop.large.update!(coins_delta: 10, was_coins_delta: 12)
    bad = [ option_row("tshirt", [ choice("colour", "nope", 5, 3), choice("nope", "red", 5, 3), choice("size", "m", 5, 3), choice("colour", "red", 5, 5),
                                   choice("colour", "black", 4, 1), choice("size", "l", 11, 9), choice("size", "s", 5, -1), choice("colour", "red", 5.5, 3) ], from: 50, to: 32) ]

    error = assert_raises(ShopItems::Sale::Refused) { ShopItems::Sale.start!(bad) }

    assert_equal [ "tshirt: colour/nope is not one of the item's choices", "tshirt: nope/red is not one of the item's choices", "tshirt: size/m is archived",
                   "tshirt: colour/red the sale surcharge 5 is not below the surcharge 5", "tshirt: colour/black adds 0 now, not 4: the list is out of date",
                   "tshirt: size/l is already on sale (+10, was +12): end that sale first", "tshirt: size/s the sale surcharge -1 can't be below 0",
                   "tshirt: colour/red `from` and `to` must be whole numbers of coins" ], error.message.lines.map(&:chomp)
    assert_equal [ 50, nil ], shop_items(:tshirt).reload.values_at(:coins, :was_coins), "the item's own line is not applied either"
    assert_equal [ 5, nil ], shop.red.reload.values_at(:coins_delta, :was_coins_delta)
    shop.colour.update!(active: false)
    assert_equal [ "tshirt: colour/red is in an archived group" ], ShopItems::Sale.plan_start([ option_row("tshirt", [ choice("colour", "red", 5, 3) ]) ]).problems
    assert_equal 0, AdminAuditEvent.count
  end

  test "a list whose options are not the right shape is refused when it is read" do
    Tempfile.create([ "sale", ".yml" ]) do |file|
      file.write("items:\n  - { key: tshirt, from: 50, to: 32, options: { colour: [ red ] } }\n")
      file.flush
      error = assert_raises(ShopItems::Sale::Refused) { ShopItems::Sale.read(file.path) }
      assert_match(/tshirt: `options:` must be \{ group_key: \{ option_key: \{ from:, to: \} \} \}/, error.message)
      file.rewind
      file.truncate(0)
      file.write("items:\n  - { key: tshirt, options: { colour: { red: { from: 5, to: 3 } } } }\n")
      file.flush
      assert_equal [ { key: "tshirt", from: nil, to: nil, options: [ { group: "colour", option: "red", from: 5, to: 3 } ] } ], ShopItems::Sale.read(file.path)
    end
  end

  test "ending puts every choice on sale back too, even on an item that is not itself on sale, archived ones included" do
    shop = make_options_shop!
    ShopItems::Sale.start!([ option_row("tshirt", [ choice("colour", "red", 5, 3) ]), option_row("poster", [], from: 40, to: 25) ])
    shop.red.reload.update!(active: false)

    plan = ShopItems::Sale.end!

    assert_equal %w[poster tshirt], plan.lines.map(&:key).sort
    tshirt = plan.lines.find { |line| line.key == "tshirt" }
    assert_equal [ :unchanged, [ [ "colour", "red", 3, 5 ] ] ], [ tshirt.status, tshirt.options.map { |line| [ line.group_key, line.option_key, line.coins_delta, line.new_coins_delta ] } ]
    assert_equal [ 5, nil ], shop.red.reload.values_at(:coins_delta, :was_coins_delta)
    assert_equal [ 50, nil ], shop_items(:tshirt).reload.values_at(:coins, :was_coins)
    assert_equal [ 40, nil ], shop_items(:poster).reload.values_at(:coins, :was_coins)
    ended = AdminAuditEvent.where(action: "shop_option_updated").order(:id).last
    assert_equal [ 3, 5, 5, nil, "shop:sale:end" ], ended.metadata.values_at("coins_before", "coins_after", "was_coins_delta_before", "was_coins_delta_after", "source")
    assert_empty ShopItems::Sale.end!.lines, "nothing is on sale any more"
  end
end
