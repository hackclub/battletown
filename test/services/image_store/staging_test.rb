require "test_helper"
require_relative "../../support/bosses_helper"

class ImageStoreStagingTest < ActiveSupport::TestCase
  include R2StubHelper
  include BossesHelper

  def key = ImageStore::Keys.generate(:boss)

  def row_for(stored)
    BossImage.create!(content: nil, storage_key: stored.key, storage_content_type: stored.content_type, width: 8, height: 6, byte_size: stored.byte_size, sha256: stored.sha256, alt: "A boss")
  end

  test "release enqueues every staged key and queues a drain" do
    keys = [ key, key ]
    assert_enqueued_jobs 1, only: ImageStore::DrainJob do
      assert_equal 2, ImageStore::Staging.release(keys)
    end
    assert_equal keys.sort, R2Deletion.pending.pluck(:object_key).sort
  end

  test "finish enqueues only the keys no row points at: the one that was saved stays" do
    kept = r2_put_picture(:boss, 1)
    lost = r2_put_picture(:boss, 2)
    row_for(kept)

    assert_equal 1, ImageStore::Staging.finish!([ kept.key, lost.key ])

    assert_equal [ lost.key ], R2Deletion.pending.pluck(:object_key)
    ImageStore::Deletions.drain
    assert_equal [ kept.key ], @r2.keys, "the saved picture's object survives, the orphan is gone"
  end

  test "nothing to do is nothing: no rows, no job" do
    assert_no_enqueued_jobs do
      assert_equal 0, ImageStore::Staging.finish!([])
      assert_equal 0, ImageStore::Staging.finish!(nil)
      assert_equal 0, ImageStore::Staging.release([ nil ])
    end
  end

  test "it never raises: a failure is logged by class and the sweeper is the backstop" do
    log = r2_capture_log do
      assert_equal 0, ImageStore::Staging.release([ "not a key" ])
    end
    assert_includes log, "could not enqueue 1 staged object(s) for deletion (ArgumentError)"
    assert_equal 0, R2Deletion.count
  end
end
