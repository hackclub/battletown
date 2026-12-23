require "test_helper"

# Items that are versions of one product merged into one item with a choice (ShopItems::Variants): the figures checked against the live rows, the
# pictures copied under keys of their own, goals moved with the choice picked, the merged items archived with their costs and pictures, all or
# nothing, audited with counts only, and a second run changes nothing. Only the local FakeR2 is ever contacted.
class ShopItemsVariantsTest < ActiveSupport::TestCase
  include R2StubHelper

  REGIONS = { "US" => 17_119, "UK" => 18_191, "IN" => 13_179 }.freeze

  setup do
    Flipper.enable(:shop_options)
    r2_fast_timeouts
    @black = mouse!("mouse_black", "Gaming mouse (black)", seed: 1)
    @white = mouse!("mouse_white", "Gaming mouse (white)", seed: 2)
    @pat = users(:onboarded)
    @sam = users(:new_user)
    @pat.update_columns(prize_key: "mouse_white")
    @sam.update_columns(prize_key: "mouse_black")
  end

  def mouse!(key, name, seed:, coins: 322, was_coins: 738, costs: REGIONS)
    item = ShopItem.create!(key: key, name: name, description: "A wireless gaming mouse.", coins: coins, was_coins: was_coins, tier: "shop",
                            kind: "regular", position: 50 + seed, requires_shipping: true, higher_value: true, blocked_countries: %w[AE BR])
    costs.each { |region, cents| ShopItemCost.create!(shop_item: item, region: region, cost_cents: cents) }
    item.attach_image(ShipImages::Processor.call(upload_file(png_bytes(30 + seed, 30, [ seed * 60 % 256, 90, 140 ]), name: "#{key}.png"),
                                                 config: ShopItems::Config.current))
    item.save!
    item
  end

  def merges(**changes)
    [ { into: "mouse_black", name: "Gaming mouse", description: "A wireless gaming mouse, in two colours.",
        group: { key: "colour", label: "Colour", required: true },
        options: [
          { key: "black", label: "Black", from_item: nil, coins_delta: 0, was_coins_delta: nil, extra_cost_cents: 0 },
          { key: "white", label: "White", from_item: "mouse_white", coins_delta: 0, was_coins_delta: nil, extra_cost_cents: 0 }
        ],
        archive: [ "mouse_white" ] }.merge(changes) ]
  end

  def white_option(**changes) = { key: "white", label: "White", from_item: "mouse_white", coins_delta: 0, was_coins_delta: nil, extra_cost_cents: 0 }.merge(changes)

  def black_option = { key: "black", label: "Black", from_item: nil, coins_delta: 0, was_coins_delta: nil, extra_cost_cents: 0 }

  def problems(list = merges) = ShopItems::Variants.plan(list).problems

  # Nothing about the shop or anyone's goal changed.
  def assert_nothing_written
    assert_equal 0, ShopOptionGroup.count
    assert_equal 0, AdminAuditEvent.count
    assert @white.reload.active
    assert_equal "Gaming mouse (black)", @black.reload.name
    assert_equal "mouse_white", @pat.reload.prize_key
  end

  test "the plan says what a run changes and writes nothing" do
    plan = ShopItems::Variants.plan(merges)

    assert_predicate plan, :ok?
    line = plan.lines.sole
    assert_equal [ "mouse_black", "colour", true, true, 1, [ "mouse_white" ], 2 ],
                 [ line.into, line.group_key, line.create_group, line.rename, line.goals_moved, line.archive, line.pictures ]
    assert_equal [ [ "black", nil, 0, nil, 0, true ], [ "white", "mouse_white", 0, nil, 0, true ] ],
                 line.options.map { |option| [ option.key, option.from_item, option.coins_delta, option.was_coins_delta, option.extra_cost_cents, option.picture ] }
    assert_equal 1, plan.changes
    assert_nothing_written
  end

  test "merging makes the group with a copy of each item's picture, renames, moves goals with the choice picked and archives the merged item" do
    plan = ShopItems::Variants.merge!(merges)

    assert_equal 1, plan.changes
    group = ShopOptionGroup.find_by!(shop_item: @black, key: "colour")
    assert_equal [ "Colour", true, true ], [ group.label, group.required, group.active ]
    black, white = ShopOption.where(group: group).in_order.to_a
    assert_equal [ [ "black", "Black", 0, nil, 0 ], [ "white", "White", 0, nil, 0 ] ],
                 [ black, white ].map { |option| [ option.key, option.label, option.coins_delta, option.was_coins_delta, option.extra_cost_cents ] }
    assert_equal ShopItem.find(@white.id).image_content, white.image_content
    assert_equal [ @white.image_sha256, @white.image_width, @white.image_height ], [ white.image_sha256, white.image_width, white.image_height ]
    assert_equal @black.image_sha256, black.image_sha256
    assert_equal [ "Gaming mouse", "A wireless gaming mouse, in two colours." ], @black.reload.values_at(:name, :description)

    assert_not @white.reload.active
    assert_predicate @white, :image?
    assert_equal REGIONS.size, ShopItemCost.where(shop_item: @white).count
    assert_equal [ "mouse_black", { "colour" => "white" } ], @pat.reload.values_at(:prize_key, :prize_options)
    assert_equal [ "mouse_black", {} ], @sam.reload.values_at(:prize_key, :prize_options)
    assert_equal "Gaming mouse (White)", @pat.goal.name
    assert_equal ShopOption.image_path_for("mouse_black", "colour", "white", white.image_sha256), @pat.goal.image
  end

  test "every change is audited by the system with keys and counts, never a player" do
    ShopItems::Variants.merge!(merges)

    rows = AdminAuditEvent.order(:id).to_a
    assert_equal %w[shop_option_group_created shop_option_created shop_option_created shop_item_updated shop_item_archived shop_items_merged], rows.map(&:action)
    assert rows.all? { |row| row.actor_id.nil? && row.metadata["by"] == "system" && row.metadata["source"] == "shop:items:variants" }
    assert_equal({ "group_key" => "colour", "options_count" => 2, "pictures_count" => 2, "goals_moved_count" => 1, "archived_count" => 1,
                   "group_created" => true, "retitled" => true, "source" => "shop:items:variants", "by" => "system" }, rows.last.metadata)
    assert_equal "name description", rows.find { |row| row.action == "shop_item_updated" }.metadata["changed"]
    assert_equal [ "ShopItem", @white.id, "mouse_black" ], rows.find { |row| row.action == "shop_item_archived" }.then { |row| [ row.subject_type, row.subject_id, row.metadata["merged_into"] ] }
    assert_no_match(/#{@pat.id}\b|images\//, rows.map { |row| row.metadata.to_json }.join)
    assert_empty rows.map(&:action) - AdminAudit::SHOP_ACTIONS
  end

  test "a second run changes nothing" do
    ShopItems::Variants.merge!(merges)
    before = AdminAuditEvent.count

    plan = ShopItems::Variants.merge!(merges)

    line = plan.lines.sole
    assert_not line.change?
    assert_equal [ false, false, 0, [], 0 ], [ line.create_group, line.rename, line.goals_moved, line.archive, line.pictures ]
    assert_equal 0, plan.changes
    assert_equal before, AdminAuditEvent.count
    assert_equal 2, ShopOption.count
  end

  test "a choice that costs more carries its extra coins, its old surcharge on sale and its extra cost" do
    small = mouse!("card_25", "Gift card ($25)", seed: 3, coins: 63, was_coins: 100, costs: { "US" => 2500, "UK" => 2500 })
    large = mouse!("card_50", "Gift card ($50)", seed: 4, coins: 125, was_coins: 200, costs: { "US" => 5000, "UK" => 5000 })
    list = [ { into: "card_25", name: "Gift card", description: nil, group: { key: "amount", label: "Amount", required: true },
               options: [ { key: "usd_25", label: "$25", from_item: nil, coins_delta: 0, was_coins_delta: nil, extra_cost_cents: 0 },
                          { key: "usd_50", label: "$50", from_item: "card_50", coins_delta: 62, was_coins_delta: 100, extra_cost_cents: 2500 } ],
               archive: [ "card_50" ] } ]

    ShopItems::Variants.merge!(list)

    option = ShopOption.find_by!(key: "usd_50")
    assert_equal [ 62, 100, 2500 ], option.values_at(:coins_delta, :was_coins_delta, :extra_cost_cents)
    assert_equal [ "Gift card", "A wireless gaming mouse." ], small.reload.values_at(:name, :description)
    assert_not large.reload.active
    assert_equal 1, AdminAuditEvent.where(action: "shop_option_created").count { |row| row.metadata["was_coins_delta"] == 100 }
  end

  test "with R2 on, each copy is a new object under its own key; no key is shared with the items" do
    r2_flag_on do
      [ @black, @white ].each do |item|
        row = ShopItem.find(item.id)
        row.attach_image(ShipImages::Processed.new(content: row.image_content, width: row.image_width, height: row.image_height,
                                                   byte_size: row.image_byte_size, sha256: row.image_sha256))
        row.save!
      end
      ShopItems::Variants.merge!(merges)
    end

    item_keys = ShopItem.where(id: [ @black.id, @white.id ]).pluck(:image_storage_key)
    option_keys = ShopOption.pluck(:image_storage_key)
    assert option_keys.all? { |key| ImageStore::Keys.valid?(key) }
    assert_empty item_keys & option_keys
    assert_equal (item_keys + option_keys).sort, @r2.keys
    assert_equal [ nil, nil ], ShopOption.pluck(:image_content)
    assert_equal ShopItem.find(@white.id).image_bytes, ShopOption.find_by!(key: "white").image_bytes
    assert_empty R2Deletion.pending
  end

  test "a picture that can't be read refuses the whole merge, and the copies already put are queued for deletion" do
    r2_flag_on do
      row = ShopItem.find(@white.id)
      row.attach_image(ShipImages::Processed.new(content: row.image_content, width: row.image_width, height: row.image_height,
                                                 byte_size: row.image_byte_size, sha256: row.image_sha256))
      row.save!
      @r2.delete_directly(row.image_storage_key)

      error = assert_raises(ShopItems::Variants::Refused) { ShopItems::Variants.merge!(merges) }
      assert_match(/A picture could not be copied \(image storage: \w+\): nothing written/, error.message)
    end

    assert_nothing_written
    assert_equal 1, R2Deletion.pending.count
  end

  test "it refuses while the shop_options flag is off for everyone" do
    Flipper.disable(:shop_options)
    Flipper.enable_actor(:shop_options, @pat)

    assert_includes problems, ShopItems::Variants::FLAG_OFF
    assert_raises(ShopItems::Variants::Refused) { ShopItems::Variants.merge!(merges) }
    assert_nothing_written
  end

  test "it refuses when the live prices moved since the file was written" do
    @white.update!(coins: 330)
    assert_includes problems, "mouse_black: choice white: the file says coins_delta 0, the live prices give 8 (the prices moved since it was written)"

    @white.update!(coins: 322, was_coins: 760)
    assert_includes problems, "mouse_black: choice white: the file says was_coins_delta nil, the live old prices give 22"

    @white.update!(was_coins: nil)
    assert_includes problems, "mouse_black: choice white: only some of mouse_black and mouse_white are on sale: put them all on sale, or none, first"
  end

  test "it refuses costs that moved, that are not one flat amount more in every region, or in other regions" do
    ShopItemCost.find_by!(shop_item: @white, region: "US").update!(cost_cents: 17_619)
    ShopItemCost.where(shop_item: @white).where.not(region: "US").find_each { |cost| cost.update!(cost_cents: cost.cost_cents + 500) }
    assert_includes problems, "mouse_black: choice white: the file says extra_cost_cents 0, the live costs give 500 (the costs moved since it was written)"

    ShopItemCost.find_by!(shop_item: @white, region: "UK").update!(cost_cents: 18_191)
    assert_includes problems, "mouse_black: choice white: mouse_white does not cost one flat amount more than mouse_black in every region " \
                              "(US 5.00, UK 0.00, IN 5.00): a choice's extra cost is the same everywhere"

    ShopItemCost.find_by!(shop_item: @white, region: "IN").destroy!
    assert_includes problems, "mouse_black: choice white: mouse_white is costed in other regions than mouse_black"

    ShopItemCost.where(shop_item: @black).delete_all
    assert_equal [ "mouse_black: has no costs: load them first (shop:costs:load), so each choice's extra cost can be checked" ], problems
  end

  test "it refuses items sent differently, a merged item with choices of its own, and an archive list that is not the merged items" do
    @white.update!(blocked_countries: %w[AE])
    assert_includes problems, "mouse_black: mouse_white is sent differently from mouse_black (blocked_countries): merge only items that differ by the choice alone"

    @white.update!(blocked_countries: %w[AE BR])
    ShopOptionGroup.create!(shop_item: @white, key: "size", label: "Size")
    assert_includes problems, "mouse_black: mouse_white has choices of its own: merge it by hand"

    assert_includes problems(merges(archive: [])), "mouse_black: `archive` must list exactly the items merged in (mouse_white)"
  end

  test "it refuses a file that is not right: no own choice, repeated keys or labels, unknown or archived items" do
    assert_includes problems(merges(options: [ white_option, white_option(key: "white2", label: "Pearl") ])),
                    "mouse_black: needs exactly one choice that is the item itself (`from_item: null`)"
    assert_includes problems(merges(options: [ black_option, white_option(key: "black") ])), "mouse_black: two choices share a key"
    assert_includes problems(merges(options: [ black_option, white_option(label: "black") ])), "mouse_black: two choices share a label"
    assert_includes problems(merges(options: [ black_option, white_option(from_item: "nope") ], archive: [ "nope" ])),
                    "mouse_black: nope is not in the shop (no item has this key)"
    assert_includes problems(merges(into: "nope")), "nope: not in the shop (no item has this key)"
    assert_includes problems(merges + merges), "Items in more than one merge: mouse_black, mouse_white"

    @white.update!(active: false)
    assert_includes problems, "mouse_black: mouse_white is archived"
  end

  test "it refuses a group already on the item with other contents" do
    group = ShopOptionGroup.create!(shop_item: @black, key: "colour", label: "Colour", required: true)
    ShopOption.create!(group: group, key: "black", label: "Black")

    assert_includes problems, "mouse_black: already has a group `colour` that is not the one in the file: fix one of them by hand"
  end

  test "the merged item can no longer be picked, and buying the kept one offers the choice" do
    ShopItems::Variants.merge!(merges)
    Prize.reload!

    prize = Prize.find("mouse_black")
    assert_equal [ "colour" ], prize.active_option_groups.map(&:key)
    assert_equal %w[black white], prize.active_option_groups.sole.options.map(&:key)
    assert_not Prize.paid.map(&:key).include?("mouse_white")
    @sam.prize_key = "mouse_white"
    assert_not @sam.valid?
  end

  test "reading a file that is not the right shape is refused" do
    file = Tempfile.create([ "variants", ".yml" ])
    file.write("merges:\n  - { into: mouse_black, options: nope }\n")
    file.flush
    assert_raises(ShopItems::Variants::Refused) { ShopItems::Variants.read(file.path) }
    assert_raises(ShopItems::Variants::Refused) { ShopItems::Variants.read("config/shop_variants/missing.yml") }
  ensure
    file&.close
    File.delete(file.path) if file
  end
end
