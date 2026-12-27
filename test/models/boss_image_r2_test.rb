require "test_helper"

# BossImage with the R2 option: attach follows the flag, a keyed row passes the database checks with no bytes, and reads follow the row.
class BossImageR2Test < ActiveSupport::TestCase
  include R2StubHelper

  def processed(seed = 1)
    bytes = r2_webp(seed)
    ShipImages::Processed.new(content: bytes, width: 9, height: 6, byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes))
  end

  def pending_keys = R2Deletion.pending.pluck(:object_key)

  test "flag off: attach keeps the bytes in the row, the key columns are written as NULL, and R2 is never asked" do
    image = BossImage.new(alt: "A boss")
    image.attach(processed(1))
    image.save!

    assert_not_nil image.content
    assert_nil image.storage_key
    assert_nil image.storage_content_type
    assert_not_predicate image, :stored_in_r2?
    assert_equal r2_webp(1), image.image_bytes
    assert_equal 0, @r2.request_count
  end

  test "flag on: attach puts the object and the saved row has a key, no bytes, and passes every database check" do
    image = BossImage.new(alt: "A boss")
    r2_flag_on { image.attach(processed(1)) }
    image.save!

    image = BossImage.find(image.id)
    assert_nil image.content
    assert_predicate image, :stored_in_r2?
    assert_equal [ image.storage_key ], @r2.keys
    assert_equal r2_webp(1), image.image_bytes
    assert_equal [ 9, 6 ], [ image.width, image.height ]
    assert_equal r2_webp(1), BossImage.content_for(image.id)
    assert_nil BossImage.content_for(0)
  end

  test "flag on: a failed put raises and assigns nothing" do
    @r2.fail_all(:put, status: 403)
    image = BossImage.new(alt: "A boss")

    assert_raises(ImageStore::Unavailable) { r2_flag_on { image.attach(processed(1)) } }

    assert_nil image.sha256
    assert_nil image.storage_key
  end

  test "flag on but not configured: attach raises NotConfigured and puts nothing" do
    ENV.delete("R2_BUCKET")
    ImageStore.reset!

    assert_raises(ImageStore::NotConfigured) { r2_flag_on { BossImage.new(alt: "A boss").attach(processed(1)) } }
    assert_equal 0, @r2.request_count
  end

  test "attach_staged assigns a picture put earlier and remembers its key for a rollback" do
    staged = r2_flag_on { ImageStore::Slots::BOSS.stage(processed(1)) }
    image = BossImage.new(alt: "A boss")
    image.attach_staged(processed(1), staged)

    assert_equal staged.stored.key, image.storage_key
    assert_equal [ staged.stored.key ], image.r2_staged_keys
    image.save!
    assert_empty image.r2_staged_keys
  end

  test "a keyed picture is listed without bytes and a missing object is Unavailable" do
    stored = r2_put_picture(:boss, 1)
    image = BossImage.create!(content: nil, storage_key: stored.key, storage_content_type: stored.content_type, width: 9, height: 6, byte_size: stored.byte_size,
                              sha256: stored.sha256, alt: "A boss")
    listed = BossImage.without_content.find(image.id)

    assert_raises(ActiveModel::MissingAttributeError) { listed.content }
    assert_equal stored.key, listed.storage_key
    @r2.delete_directly(stored.key)
    assert_raises(ImageStore::Unavailable) { listed.image_bytes }
  end

  test "destroying a keyed picture enqueues its object in the same transaction" do
    stored = r2_put_picture(:boss, 1)
    image = BossImage.create!(content: nil, storage_key: stored.key, storage_content_type: stored.content_type, width: 9, height: 6, byte_size: stored.byte_size,
                              sha256: stored.sha256, alt: "A boss")

    BossImage.without_content.find(image.id).destroy!

    assert_equal [ stored.key ], pending_keys
  end
end
