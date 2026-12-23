# A picture for each shop option (the owner, 2026-12-09: "Black" and "White" show their own mouse, and whatever choice is picked shows its
# picture, else the item's). Stored exactly like a shop item's picture (ShopItem, ImageStore::Slots::OPTION): the re-encoded WebP from
# ShipImages::Processor, its bytes in `image_content` or, when the `r2_storage` flag was on at upload, in the private R2 bucket under
# `image_storage_key` (kind `shop`, so the key format every image table and r2_deletions check stays the same). Every query that lists
# options leaves the bytes out (ShopOption.without_content).
#
# The same two checks as shop_items: a picture is absent or whole (every fact set, the bytes somewhere, bytes kept here a WebP of the stated
# size, at most 5,000,000 bytes), and a key comes with its content type and has the key format. One object belongs to one row (the unique
# partial index), so removing one option's picture never removes another's.
#
# Expand-only: nullable columns. Old pods ignore them.
class AddPictureToShopOptions < ActiveRecord::Migration[8.1]
  # Keep in step with ImageStore::Keys::FORMAT and AddR2StorageToImages::KEY_FORMAT (a test asserts all agree).
  KEY_FORMAT = '^images/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.webp$'.freeze
  MAGIC = <<~SQL.squish.freeze
    SUBSTRING(image_content FROM 1 FOR 4) = '\\x52494646'::bytea AND SUBSTRING(image_content FROM 9 FOR 4) = '\\x57454250'::bytea
  SQL

  def change
    add_column :shop_options, :image_content, :binary
    add_column :shop_options, :image_width, :integer
    add_column :shop_options, :image_height, :integer
    add_column :shop_options, :image_byte_size, :integer
    add_column :shop_options, :image_sha256, :string, limit: 64
    add_column :shop_options, :image_storage_key, :string, limit: 120
    add_column :shop_options, :image_storage_content_type, :string, limit: 40
    add_index :shop_options, :image_storage_key, unique: true, where: "image_storage_key IS NOT NULL"

    add_check_constraint :shop_options, <<~SQL.squish, name: "shop_options_image_check"
      (image_content IS NULL AND image_storage_key IS NULL AND image_width IS NULL AND image_height IS NULL AND image_byte_size IS NULL AND image_sha256 IS NULL)
      OR ((image_content IS NOT NULL OR image_storage_key IS NOT NULL) AND image_width > 0 AND image_height > 0
          AND image_byte_size >= 1 AND image_byte_size <= 5000000 AND image_sha256::text ~ '^[0-9a-f]{64}$'
          AND (image_content IS NULL OR (octet_length(image_content) = image_byte_size AND #{MAGIC})))
    SQL
    add_check_constraint :shop_options, "(image_storage_key IS NULL) = (image_storage_content_type IS NULL) AND (image_storage_key IS NULL OR " \
                                        "(image_storage_key ~ '#{KEY_FORMAT}' AND image_storage_content_type = 'image/webp'))",
                         name: "shop_options_image_storage_key_check"
  end
end
