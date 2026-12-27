require "test_helper"
require_relative "../support/ship_images_helper"

# ShopItem pictures with the R2 option: attach_image and remove_image follow the flag, the row stays valid for the database, and replacing or
# removing a keyed picture enqueues its old object.
class ShopItemR2Test < ActiveSupport::TestCase
  include R2StubHelper

  def processed(seed = 1) = ShipImages::Processor.call(upload_file(png_bytes(30 + seed, 20, [ seed * 30 % 256, 80, 160 ])), config: ShopItems::Config.current)

  def pending_keys = R2Deletion.pending.pluck(:object_key)

  setup { @item = shop_items(:poster) }

  test "flag off: the picture is in the row, with NULL key columns" do
    @item.attach_image(processed(1))
    @item.save!

    item = ShopItem.find(@item.id)
    assert_not_nil item.image_content
    assert_nil item.image_storage_key
    assert_predicate item, :image?
    assert_equal 0, @r2.request_count
  end

  test "flag on: the object is put, the row has the key and facts and no bytes, and image_bytes reads R2" do
    picture = processed(1)
    r2_flag_on { @item.attach_image(picture) }
    @item.save!

    item = ShopItem.find(@item.id)
    assert_nil item.image_content
    assert_equal [ item.image_storage_key ], @r2.keys
    assert_equal picture.content, item.image_bytes
    assert_equal [ picture.width, picture.height, picture.byte_size, picture.sha256 ], [ item.image_width, item.image_height, item.image_byte_size, item.image_sha256 ]
    assert_predicate item, :image?
  end

  test "flag on: a failed put changes nothing on the item" do
    @r2.fail_all(:put, status: 403)

    assert_raises(ImageStore::Unavailable) { r2_flag_on { @item.attach_image(processed(1)) } }

    assert_not_predicate @item, :image?
    assert_not_predicate @item, :changed?
  end

  test "replacing a keyed picture enqueues the old object; replacing a Postgres picture enqueues nothing" do
    r2_flag_on { @item.attach_image(processed(1)) }
    @item.save!
    old_key = @item.image_storage_key

    r2_flag_on { @item.attach_image(processed(2)) }
    @item.save!

    assert_equal [ old_key ], pending_keys
    assert_not_equal old_key, @item.image_storage_key

    other = shop_items(:tshirt)
    other.attach_image(processed(3))
    other.save!
    other.attach_image(processed(4))
    other.save!
    assert_equal [ old_key ], pending_keys
  end

  test "remove_image clears every storage column and enqueues the key" do
    r2_flag_on { @item.attach_image(processed(1)) }
    @item.save!
    key = @item.image_storage_key

    @item.remove_image
    @item.save!

    item = ShopItem.find(@item.id)
    assert_not_predicate item, :image?
    assert_equal [ nil ] * 7, [ item.image_content, item.image_storage_key, item.image_storage_content_type, item.image_width, item.image_height, item.image_byte_size, item.image_sha256 ]
    assert_equal [ key ], pending_keys
  end

  test "a save that fails after the put keeps the staged key for the caller's cleanup" do
    r2_flag_on { @item.attach_image(processed(1)) }
    @item.name = ""

    assert_not @item.save
    assert_equal @r2.keys, @item.r2_staged_keys
    ImageStore::Staging.finish!(@item.r2_staged_keys)
    assert_equal @r2.keys, pending_keys
  end

  test "image_content_for follows the row" do
    picture = processed(1)
    r2_flag_on { @item.attach_image(picture) }
    @item.save!

    assert_equal picture.content, ShopItem.image_content_for(@item.key)
  end
end
