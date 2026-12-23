require "test_helper"
require_relative "../../support/r2_rows_helper"

# The backfill against a writer that rewrites the same row while the backfill holds its object. Real threads on real connections, so this commits
# (no wrapping transaction) and cleans up after itself. The ordering is forced with the backfill's test hooks and a queue, not with sleeps that the
# outcome depends on: the writer holds the row lock until it has been told the backfill is about to update.
class ImageStoreBackfillConcurrencyTest < ActiveSupport::TestCase
  include R2RowsHelper

  self.use_transactional_tests = false

  setup do
    BossImage.delete_all
    R2Deletion.delete_all
    r2_fast_timeouts
    ActiveRecord::Base.connection_pool.disable_query_cache!
  end

  teardown do
    ActiveRecord::Base.connection_pool.enable_query_cache!
    BossImage.delete_all
    R2Deletion.delete_all
  end

  test "a writer that rewrites the row under the backfill's feet wins: the conditional update matches nothing, the object is thrown away, the new bytes stay in Postgres" do
    row = pg_row(ImageStore::Slots::BOSS, 1)
    fresh = r2_webp(2)
    locked = Queue.new
    writer = nil

    hooks = {
      before_update: lambda do |_id|
        # A second connection takes the row lock and rewrites the picture (new bytes, key NULL: what every writer does) before the backfill's UPDATE.
        writer = Thread.new do
          BossImage.transaction do
            BossImage.where(id: row.id).lock.pick(:id)
            locked << :held
            sleep 0.2 # still holding the lock while the backfill's UPDATE queues behind it
            BossImage.where(id: row.id).update_all(content: fresh, byte_size: fresh.bytesize, sha256: Digest::SHA256.hexdigest(fresh), storage_key: nil, storage_content_type: nil)
          end
        ensure
          ActiveRecord::Base.connection_pool.release_connection
        end
        locked.pop
      end
    }

    result = ImageStore::Backfill.call("boss_images", ImageStore::Slots::BOSS, apply: true, hooks: hooks)
    writer.join

    assert_equal [ 0, 1 ], [ result.moved, result.raced ]
    assert_nil state(row).first, "no key: the row serves its new bytes from Postgres"
    assert_equal fresh, bytes_of(row)
    assert_empty @r2.keys, "the object the backfill put was deleted again"
  end

  test "a row deleted between the put and the update: nothing is updated and the object does not linger" do
    row = pg_row(ImageStore::Slots::BOSS, 3)

    result = ImageStore::Backfill.call("boss_images", ImageStore::Slots::BOSS, apply: true,
                                       hooks: { after_put: ->(id) { Thread.new { BossImage.where(id: id).delete_all; ActiveRecord::Base.connection_pool.release_connection }.join } })

    assert_equal [ 0, 1 ], [ result.moved, result.raced ]
    assert_not BossImage.exists?(row.id)
    assert_empty @r2.keys
  end

  test "an upload with the flag on during the run is never selected and stays in R2 only" do
    first = pg_row(ImageStore::Slots::BOSS, 4)
    live = nil
    hooks = { after_put: lambda { |_id|
      live ||= Thread.new { r2_row(ImageStore::Slots::BOSS, 5); ActiveRecord::Base.connection_pool.release_connection }.tap(&:join)
    } }

    result = ImageStore::Backfill.call("boss_images", ImageStore::Slots::BOSS, apply: true, hooks: hooks)

    assert_equal 1, result.moved
    assert_equal 0, result.remaining
    assert_equal 2, BossImage.where.not(storage_key: nil).count
    assert_equal 1, BossImage.where(content: nil).count, "the live upload kept its R2-only state"
    assert_not_nil state(first).first
    assert_equal 2, @r2.keys.size, "the backfill put nothing for the live upload"
  end

  test "a writer that commits key NULL after the backfill set its key leaves the new bytes in Postgres and the old object for the sweeper" do
    row = pg_row(ImageStore::Slots::BOSS, 6)
    ImageStore::Backfill.call("boss_images", ImageStore::Slots::BOSS, apply: true)
    old_key = state(row).first
    fresh = r2_webp(7)

    # A writer that had loaded the row before the move: it writes every storage column, the key included.
    BossImage.where(id: row.id).update_all(content: fresh, byte_size: fresh.bytesize, sha256: Digest::SHA256.hexdigest(fresh), storage_key: nil, storage_content_type: nil)

    assert_nil state(row).first
    assert_equal fresh, bytes_of(row)
    assert_equal [ old_key ], @r2.keys

    dry = ImageStore::Sweep.call(now: 25.hours.from_now)
    assert_equal [ 1, 0 ], [ dry.orphans, dry.deleted ]
    applied = ImageStore::Sweep.call(apply: true, now: 25.hours.from_now)
    assert_equal 1, applied.deleted
    assert_empty @r2.keys
  end
end
