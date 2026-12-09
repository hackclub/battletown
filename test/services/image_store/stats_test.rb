require "test_helper"
require_relative "../../support/r2_rows_helper"

class ImageStoreStatsTest < ActiveSupport::TestCase
  include R2RowsHelper

  def table(name, snapshot = ImageStore::Stats.tables) = snapshot.find { |entry| entry.table == name }

  test "each table counts its rows by where the picture is: Postgres only, both, R2 only, and the share moved" do
    2.times { |index| pg_row(ImageStore::Slots::BOSS, index + 1) }
    both_row(ImageStore::Slots::BOSS, 3)
    r2_row(ImageStore::Slots::BOSS, 4)

    boss = table("boss_images")

    assert_equal [ 4, 2, 2, 1, 1 ], [ boss.total, boss.in_r2, boss.postgres_only, boss.both, boss.r2_only ]
    assert_equal 50, boss.percent_moved
  end

  test "an empty table is fully moved, not a division by zero" do
    BossImage.delete_all

    assert_equal [ 0, 100 ], [ table("boss_images").total, table("boss_images").percent_moved ]
  end

  test "every table has a line, in the order the runbook backfills them" do
    assert_equal %w[shop_items shop_options boss_images bosses_art slack_profiles ship_images], ImageStore::Stats.tables.map(&:table)
  end

  test "the legacy boss art is counted too" do
    pg_row(ImageStore::Slots::LEGACY, 5)
    both_row(ImageStore::Slots::LEGACY, 6)

    legacy = table("bosses_art")
    assert_equal [ 2, 1, 1, 1 ], [ legacy.total, legacy.in_r2, legacy.postgres_only, legacy.both ]
  end

  test "reading the counts never reads a picture" do
    Array.new(2) { |index| pg_row(ImageStore::Slots::BOSS, 10 + index) }
    sql = []
    callback = ->(*, payload) { sql << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { ImageStore::Stats.tables }

    selects = sql.select { |statement| statement.match?(/\ASELECT\b/i) }
    assert_equal 6, selects.size, "one query per table"
    assert(selects.all? { |statement| statement.include?("COUNT(*) FILTER") }, "counts only: a picture column is only ever tested for NULL")
  end

  test "the snapshot has the configuration state, the flag, the breaker, deletions and the last runs, and no value of any setting" do
    ImageStore::Deletions.enqueue([ ImageStore::Keys.generate(:ship) ])
    JobRun.create!(name: "r2:sweep", started_at: 2.hours.ago, finished_at: 2.hours.ago, status: "ok", counts: { "listed" => 4, "orphans" => 0 })

    snapshot = ImageStore::Stats.snapshot

    assert_equal [ true, [], :local, "off", "closed" ], snapshot.values_at(:configured, :problems, :endpoint_kind, :flag, :breaker)
    assert_equal 1, snapshot[:deletions][:pending]
    assert_equal 4, snapshot[:runs][:sweep].counts["listed"]
    assert_nil snapshot[:runs][:backfill]
    inspected = snapshot.inspect
    [ R2StubHelper::SECRET, R2StubHelper::KEY_ID, R2StubHelper::BUCKET, "127.0.0.1" ].each { |secret| assert_not_includes inspected, secret }
  end

  test "flag states: off, partial for a group, on for everyone" do
    assert_equal "off", ImageStore::Stats.flag_state
    Flipper.enable_group(:r2_storage, :admins)
    assert_equal "partial", ImageStore::Stats.flag_state
    Flipper.enable(:r2_storage)
    assert_equal "on", ImageStore::Stats.flag_state
  end

  test "not configured: the problems are names" do
    ENV.delete("R2_BUCKET")
    ImageStore.reset!

    snapshot = ImageStore::Stats.snapshot

    assert_equal [ false, [ "R2_BUCKET" ] ], [ snapshot[:configured], snapshot[:problems] ]
  end
end
