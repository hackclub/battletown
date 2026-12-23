require "test_helper"

# ImageStore::Backed on a scratch model over boss_images (the real models include it in the packages that follow this one).
class ImageStoreBackedTest < ActiveSupport::TestCase
  include R2StubHelper

  class ScratchImage < ApplicationRecord
    self.table_name = "boss_images"
    include ImageStore::Backed
    stores_image_in ImageStore::Slots::BOSS
  end

  def processed(seed = 1)
    bytes = r2_webp(seed)
    ShipImages::Processed.new(content: bytes, width: 9, height: 6, byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes))
  end

  # A row in Postgres (the old shape).
  def postgres_row(seed = 1)
    picture = processed(seed)
    ScratchImage.create!(content: picture.content, width: 9, height: 6, byte_size: picture.byte_size, sha256: picture.sha256, alt: "A boss")
  end

  # A row in R2 (the flag was on when it was made).
  def r2_row(seed = 1)
    row = ScratchImage.new(alt: "A boss", width: 9, height: 6)
    r2_flag_on { ImageStore::Slots::BOSS.attach(row, processed(seed)) }
    row.save!
    row
  end

  def pending_keys = R2Deletion.pending.pluck(:object_key)

  test "replacing a picture enqueues the old key, in the same transaction, and queues a drain" do
    row = r2_row(1)
    old_key = row.storage_key
    replacement = processed(2)

    assert_enqueued_jobs 1, only: ImageStore::DrainJob do
      r2_flag_on { ImageStore::Slots::BOSS.attach(row, replacement) }
      row.save!
    end

    assert_equal [ old_key ], pending_keys
    assert_not_equal old_key, row.storage_key
    assert_equal 2, @r2.keys.size, "the old object is still there until the drain runs"
    ImageStore::Deletions.drain
    assert_equal [ row.storage_key ], @r2.keys
  end

  test "replacing an R2 picture with a Postgres one (the flag was turned off) clears the key, writes the bytes and enqueues the old object" do
    row = r2_row(1)
    old_key = row.storage_key
    picture = processed(2)

    ImageStore::Slots::BOSS.attach(row, picture) # flag off: Postgres
    row.save!

    row.reload
    assert_nil row.storage_key
    assert_nil row.storage_content_type
    assert_equal picture.content, row.content
    assert_equal [ old_key ], pending_keys
  end

  test "clearing the key enqueues it, and a row that never had one enqueues nothing" do
    row = r2_row
    key = row.storage_key
    row.update!(content: r2_webp, storage_key: nil, storage_content_type: nil)
    assert_equal [ key ], pending_keys

    plain = postgres_row(5)
    assert_no_difference -> { R2Deletion.count } do
      ImageStore::Slots::BOSS.attach(plain, processed(6)) # Postgres to Postgres
      plain.save!
    end
  end

  test "an update that does not touch the key enqueues nothing and queues no job" do
    row = r2_row

    assert_no_enqueued_jobs only: ImageStore::DrainJob do
      row.update!(alt: "Another description")
    end
    assert_empty pending_keys
  end

  test "destroying a row enqueues its key, and destroying a Postgres row enqueues nothing" do
    row = r2_row
    key = row.storage_key
    assert_enqueued_jobs 1, only: ImageStore::DrainJob do
      row.destroy!
    end
    assert_equal [ key ], pending_keys

    assert_no_difference -> { R2Deletion.count } do
      postgres_row(9).destroy!
    end
  end

  test "a save that is rolled back afterwards enqueues the object it had staged, and a committed one keeps it" do
    row = ScratchImage.new(alt: "A boss", width: 9, height: 6)
    r2_flag_on { ImageStore::Slots::BOSS.attach(row, processed(3)) }
    staged = row.storage_key
    assert_equal [ staged ], row.r2_staged_keys

    # What Ships::Submit does when a later step refuses: the save went through, then the whole transaction is rolled back.
    ActiveRecord::Base.transaction(requires_new: true) do
      row.save!
      raise ActiveRecord::Rollback
    end

    assert_equal [ staged ], pending_keys
    assert_empty row.r2_staged_keys
    assert_not ScratchImage.exists?(storage_key: staged)

    kept = r2_row(4)
    assert_empty kept.r2_staged_keys, "after a commit the record forgets what it staged"
    assert_not_includes pending_keys, kept.storage_key
  end

  test "a rollback does not enqueue a staged key that a row ended up using" do
    row = r2_row(1)
    row.r2_staged(row.storage_key)

    ActiveRecord::Base.transaction(requires_new: true) do
      row.update!(alt: "changed")
      raise ActiveRecord::Rollback
    end
    assert_empty pending_keys
  end

  test "attach with the flag off keeps the picture in Postgres and writes every storage column explicitly" do
    row = ScratchImage.new(alt: "A boss", width: 9, height: 6)
    picture = processed

    staged = ImageStore::Slots::BOSS.attach(row, picture)

    assert_nil staged.stored
    assert_equal picture.content, row.content
    assert_nil row.storage_key
    row.save!
    assert_equal 0, @r2.request_count
    assert_equal %w[byte_size content sha256 storage_content_type storage_key], ImageStore::Slots::BOSS.columns.sort
  end

  test "attach marks the key columns as changed even when they were already nil, so the UPDATE writes them" do
    row = postgres_row
    ImageStore::Slots::BOSS.attach(row, processed(2))

    assert_includes row.changed, "storage_key"
    assert_includes row.changed, "storage_content_type"
  end

  test "detach clears every storage column and the next save enqueues the old key" do
    row = r2_row
    key = row.storage_key
    ImageStore::Slots::BOSS.detach(row)
    assert_nil row.storage_key
    row.assign_attributes(content: r2_webp, byte_size: r2_webp.bytesize, sha256: "a" * 64) # a row must keep some bytes: this is only the storage-column part
    row.save!
    assert_equal [ key ], pending_keys
  end

  # A backfilled row: the same picture in both places. The stub's copy is changed (same length) to prove which one a read uses.
  def row_in_both(seed)
    row = postgres_row(seed)
    bytes = r2_webp(seed).b
    changed = bytes.dup.tap { |copy| copy.setbyte(-1, copy.getbyte(-1) ^ 1) }
    key = ImageStore::Keys.generate(:boss)
    @r2.put_directly(key, changed)
    row.update_columns(storage_key: key, storage_content_type: "image/webp")
    [ ScratchImage.select(ScratchImage.column_names - [ "content" ]).find(row.id), changed ]
  end

  test "the slot reads from R2 when the row has a key (even when it also has bytes), else from Postgres" do
    row = r2_row(1)
    assert_equal r2_webp(1), ImageStore::Slots::BOSS.read(ScratchImage.select(ScratchImage.column_names - [ "content" ]).find(row.id))

    loaded, changed = row_in_both(2)
    assert_equal changed, ImageStore::Slots::BOSS.read(loaded), "a row with a key and bytes reads R2"
    assert_not_equal r2_webp(2), changed

    only_pg = postgres_row(4)
    assert_equal r2_webp(4), ImageStore::Slots::BOSS.read(ScratchImage.select(ScratchImage.column_names - [ "content" ]).find(only_pg.id))
  end

  test "the record answers stored_in_r2? and image_bytes for either kind of row" do
    r2 = r2_row(1)
    pg = postgres_row(2)

    assert_predicate r2, :stored_in_r2?
    assert_not pg.stored_in_r2?
    assert_equal r2_webp(1), ScratchImage.select(ScratchImage.column_names - [ "content" ]).find(r2.id).image_bytes
    assert_equal r2_webp(2), ScratchImage.select(ScratchImage.column_names - [ "content" ]).find(pg.id).image_bytes
  end

  test "a read that cannot reach R2 raises instead of falling back to the retained bytes" do
    loaded, = row_in_both(2)
    @r2.fail_all(:get, status: 503)
    r2_fast_timeouts

    assert_raises(ImageStore::Unavailable) { ImageStore::Slots::BOSS.read(loaded) }
  end
end
