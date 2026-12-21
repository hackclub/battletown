require "test_helper"
require "rake"

# bin/rails shop:items:variants (ShopItems::Variants): a dry run by default, APPLY=1 to merge, a refused file exits 1 having written nothing; and the
# December 2026 file is clean against the dev snapshot of the live Armoury with production's costs and sale loaded.
class ShopVariantsTaskTest < ActiveSupport::TestCase
  FILE = Rails.root.join("config/shop_variants/2026-12.yml").to_s
  BLACK = "logitech_g_pro_x_superlight_2_black".freeze
  WHITE = "logitech_g_pro_x_superlight_2_white".freeze

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("shop:items:variants")
    @env = ENV.to_h.slice("FILE", "APPLY")
    ENV.delete("FILE")
    ENV.delete("APPLY")
    Flipper.enable(:shop_options)
  end

  teardown do
    %w[FILE APPLY].each { |name| @env.key?(name) ? ENV[name] = @env[name] : ENV.delete(name) }
  end

  # Runs the task with these settings, returning [stdout, exit status or nil].
  def run_task(**env)
    env.each { |key, value| ENV[key.to_s] = value }
    Rake::Task["shop:items:variants"].reenable
    status = nil
    output = capture_io do
      Rake::Task["shop:items:variants"].invoke
    rescue SystemExit => exit
      status = exit.status
    end.first
    [ output, status ]
  ensure
    env.each_key { |key| ENV.delete(key.to_s) }
  end

  # The local Armoury as production has it on 2026-12-09: the dev snapshot (names, prices, pictures), the costs file and the December sale.
  def live_armoury!
    ShopItems::LiveSnapshot.call
    ShopItems::CostsLoad.load!(ShopItems::CostsLoad.read(Rails.root.join("config/shop_costs/2026-12-08.yml").to_s))
    ShopItems::Sale.start!(ShopItems::Sale.read(Rails.root.join("config/shop_sales/2026-12.yml").to_s))
    AdminAuditEvent.delete_all
  end

  test "the December 2026 file is a clean dry run against the dev snapshot with the live costs and sale, and writes nothing" do
    live_armoury!
    users(:onboarded).update_columns(prize_key: WHITE)

    output, status = run_task(FILE: FILE)

    assert_nil status
    assert_equal <<~TEXT, output
      shop:items:variants into=#{BLACK} option=colour/black from=#{BLACK} coins_delta=0 was=- extra_cost_cents=0 picture=true
      shop:items:variants into=#{BLACK} option=colour/white from=#{WHITE} coins_delta=0 was=- extra_cost_cents=0 picture=true
      shop:items:variants into=#{BLACK} group=colour group_created=true pictures=2 renamed=true goals_moved=1 archived=#{WHITE} would_merge
      shop:items:variants DRY RUN (nothing written; add APPLY=1 to write) merges=1 changes=1
    TEXT
    assert_equal 0, ShopOptionGroup.count
    assert_equal 0, AdminAuditEvent.count
    assert ShopItem.find_by!(key: WHITE).active
  end

  test "the Steam gift cards and the grants stay as they are: only the SUPERLIGHT mice are merged" do
    merges = ShopItems::Variants.read(FILE)

    assert_equal [ BLACK ], merges.map { |merge| merge[:into] }
    assert_equal [ WHITE ], merges.flat_map { |merge| merge[:archive] }
    keys = merges.flat_map { |merge| [ merge[:into], *merge[:archive], *merge[:options].filter_map { |option| option[:from_item] } ] }
    assert_empty keys.grep(/steam|framework|credits_3d/)
  end

  test "APPLY=1 merges the mice, audited; the Steam cards are untouched; a second run changes nothing" do
    live_armoury!
    users(:onboarded).update_columns(prize_key: WHITE)
    steam = ShopItem.where("key LIKE 'steam_gift_card_%'").order(:key).pluck(:key, :name, :coins, :active)

    output, status = run_task(FILE: FILE, APPLY: "1")

    assert_nil status
    assert_includes output, "group_created=true pictures=2 renamed=true goals_moved=1 archived=#{WHITE} merged\n"
    assert_includes output, "shop:items:variants APPLIED merges=1 changes=1\n"
    black = ShopItem.find_by!(key: BLACK)
    assert_equal [ "Logitech G PRO X SUPERLIGHT 2", 322, 738 ], black.values_at(:name, :coins, :was_coins)
    assert_equal %w[black white], ShopOption.joins(:group).where(shop_option_groups: { shop_item_id: black.id, key: "colour" }).in_order.pluck(:key)
    assert ShopOption.all.all?(&:image?)
    assert_not ShopItem.find_by!(key: WHITE).active
    assert_equal [ BLACK, { "colour" => "white" } ], users(:onboarded).reload.values_at(:prize_key, :prize_options)
    assert_equal steam, ShopItem.where("key LIKE 'steam_gift_card_%'").order(:key).pluck(:key, :name, :coins, :active)
    assert_equal 1, AdminAuditEvent.where(action: "shop_items_merged").count

    output, status = run_task(FILE: FILE, APPLY: "1")
    assert_nil status
    assert_includes output, "group_created=false pictures=0 renamed=false goals_moved=0 archived=- unchanged\n"
    assert_includes output, "shop:items:variants APPLIED merges=1 changes=0\n"
    assert_equal 1, AdminAuditEvent.where(action: "shop_items_merged").count
  end

  test "a refused file prints each reason and exits 1 without writing anything" do
    live_armoury!
    Flipper.disable(:shop_options)

    output, status = run_task(FILE: FILE, APPLY: "1")

    assert_equal 1, status
    assert_includes output, "shop:items:variants REFUSED #{ShopItems::Variants::FLAG_OFF}\n"
    assert_includes output, "shop:items:variants nothing written\n"
    assert_equal 0, ShopOptionGroup.count
    assert ShopItem.find_by!(key: WHITE).active
  end

  test "a file that is not there is refused" do
    output, status = run_task(FILE: "config/shop_variants/nope.yml")

    assert_equal 1, status
    assert_equal "shop:items:variants REFUSED No merge list at config/shop_variants/nope.yml\nshop:items:variants nothing written\n", output
  end
end
