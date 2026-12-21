require "test_helper"
require "rake"

class ShopSaleTaskTest < ActiveSupport::TestCase
  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("shop:sale:apply")
    Rake::Task["shop:sale:apply"].reenable
    Rake::Task["shop:sale:end"].reenable
    @env = ENV.to_h.slice("FILE", "APPLY")
    ENV.delete("FILE")
    ENV.delete("APPLY")
    @file = Tempfile.create([ "sale", ".yml" ])
    @file.write(<<~YAML)
      items:
        - { key: tshirt, from: 50, to: 32 }
        - { key: poster, from: 40, to: 25 }
    YAML
    @file.flush
  end

  teardown do
    @file.close
    File.delete(@file.path)
    %w[FILE APPLY].each { |name| @env.key?(name) ? ENV[name] = @env[name] : ENV.delete(name) }
  end

  # Runs a task with these settings, returning [stdout, exit status or nil].
  def run_task(name, **env)
    env.each { |key, value| ENV[key.to_s] = value }
    Rake::Task[name].reenable
    status = nil
    output = capture_io do
      Rake::Task[name].invoke
    rescue SystemExit => exit
      status = exit.status
    end.first
    [ output, status ]
  ensure
    env.each_key { |key| ENV.delete(key.to_s) }
  end

  test "apply is a dry run by default: it prints each item and writes nothing" do
    output, status = run_task("shop:sale:apply", FILE: @file.path)

    assert_nil status
    assert_equal <<~TEXT, output
      shop:sale:apply key=tshirt coins=50 new_coins=32 was=50 would_change
      shop:sale:apply key=poster coins=40 new_coins=25 was=40 would_change
      shop:sale:apply DRY RUN (nothing written; add APPLY=1 to write) items=2 changes=2
    TEXT
    assert_equal [ 50, nil ], shop_items(:tshirt).reload.values_at(:coins, :was_coins)
    assert_equal 0, AdminAuditEvent.count
  end

  test "APPLY=1 puts the items on sale, audited; a second run changes nothing" do
    output, status = run_task("shop:sale:apply", FILE: @file.path, APPLY: "1")

    assert_nil status
    assert_includes output, "shop:sale:apply key=tshirt coins=50 new_coins=32 was=50 changed\n"
    assert_includes output, "shop:sale:apply APPLIED items=2 changes=2\n"
    assert_equal [ 32, 50 ], shop_items(:tshirt).reload.values_at(:coins, :was_coins)
    assert_equal 2, AdminAuditEvent.where(action: "shop_item_updated", actor_id: nil).count

    output, = run_task("shop:sale:apply", FILE: @file.path, APPLY: "1")
    assert_includes output, "shop:sale:apply key=tshirt coins=32 new_coins=32 was=50 unchanged\n"
    assert_includes output, "changes=0\n"
    assert_equal 2, AdminAuditEvent.count
  end

  test "a refused list prints every reason, writes nothing and exits 1, dry run or not" do
    File.write(@file.path, "items:\n  - { key: tshirt, from: 50, to: 32 }\n  - { key: signup_sticker, from: 0, to: 0 }\n  - { key: nope, from: 10, to: 5 }\n")

    [ {}, { APPLY: "1" } ].each do |env|
      output, status = run_task("shop:sale:apply", FILE: @file.path, **env)

      assert_equal 1, status
      assert_equal <<~TEXT, output
        shop:sale:apply REFUSED signup_sticker: is the free signup item, which is never on sale
        shop:sale:apply REFUSED nope: not in the shop (no item has this key)
        shop:sale:apply nothing written
      TEXT
    end
    assert_equal [ 50, nil ], shop_items(:tshirt).reload.values_at(:coins, :was_coins)
    assert_equal 0, AdminAuditEvent.count
  end

  test "apply without a file is refused" do
    output, status = run_task("shop:sale:apply")

    assert_equal 1, status
    assert_match(/REFUSED No price list/, output)
  end

  test "end is a dry run by default, and APPLY=1 puts every price back" do
    run_task("shop:sale:apply", FILE: @file.path, APPLY: "1")

    output, status = run_task("shop:sale:end")
    assert_nil status
    assert_includes output, "shop:sale:end key=tshirt coins=32 new_coins=50 was=- would_change\n"
    assert_includes output, "shop:sale:end DRY RUN (nothing written; add APPLY=1 to write) items=2 changes=2\n"
    assert_equal [ 32, 50 ], shop_items(:tshirt).reload.values_at(:coins, :was_coins)

    output, = run_task("shop:sale:end", APPLY: "1")
    assert_includes output, "shop:sale:end APPLIED items=2 changes=2\n"
    assert_equal [ 50, nil ], shop_items(:tshirt).reload.values_at(:coins, :was_coins)
    assert_equal [ 40, nil ], shop_items(:poster).reload.values_at(:coins, :was_coins)
    assert_equal 4, AdminAuditEvent.count
  end

  test "the December 2026 list is a clean dry run against the live prices" do
    ShopItems::LiveSnapshot.rows.each_with_index do |row, index|
      ShopItem.create!(key: row[:key], name: row[:name], description: row[:description], coins: row[:coins], tier: "shop", kind: "regular", position: 100 + index)
    end

    output, status = run_task("shop:sale:apply", FILE: Rails.root.join("config/shop_sales/2026-12.yml").to_s)

    assert_nil status
    assert_includes output, "shop:sale:apply key=bambu_a1_mini coins=1102 new_coins=463 was=1102 would_change\n"
    assert_includes output, "items=15 changes=15\n"
  end

  test "a choice on sale gets a line of its own under its item, on apply and on end, and changes= counts it" do
    group = ShopOptionGroup.create!(shop_item: shop_items(:tshirt), key: "colour", label: "Colour")
    red = ShopOption.create!(group: group, key: "red", label: "Red", coins_delta: 5)
    File.write(@file.path, "items:\n  - { key: tshirt, from: 50, to: 32, options: { colour: { red: { from: 5, to: 3 } } } }\n")

    output, status = run_task("shop:sale:apply", FILE: @file.path, APPLY: "1")

    assert_nil status
    assert_equal <<~TEXT, output
      shop:sale:apply key=tshirt coins=50 new_coins=32 was=50 changed
      shop:sale:apply key=tshirt option=colour/red coins_delta=5 new_coins_delta=3 was=5 changed
      shop:sale:apply APPLIED items=1 changes=2
    TEXT
    assert_equal [ 3, 5 ], red.reload.values_at(:coins_delta, :was_coins_delta)

    output, = run_task("shop:sale:end")
    assert_includes output, "shop:sale:end key=tshirt option=colour/red coins_delta=3 new_coins_delta=5 was=- would_change\n"
    assert_includes output, "items=1 changes=2\n"
    run_task("shop:sale:end", APPLY: "1")
    assert_equal [ 5, nil ], red.reload.values_at(:coins_delta, :was_coins_delta)
    assert_equal 4, AdminAuditEvent.where(actor_id: nil).count
  end
end
