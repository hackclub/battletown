# Lets each stored image live in Cloudflare R2 instead of in its bytea column (ImageStore, app/services/image_store.rb). A row with an object key
# reads its bytes from R2, a row without one reads the bytea as before, so nothing changes until the r2_storage flag is on or a backfill has run.
#
# EXPAND ONLY, because production deploys from main and runs db:prepare while the previous release may still be serving: every column is new and
# nullable, no bytea column is dropped or nulled (a later "contract" release does that after verification), and the only things relaxed are the
# two NOT NULLs on `content` and the two checks that said "the bytes are here". Everything an old pod writes is still valid. The unchanged checks
# (octet_length(content) = byte_size, the long boss_images check) keep protecting Postgres-stored rows: a CHECK that evaluates to NULL passes, so
# they simply skip a row whose content is NULL, while every width, size and sha256 term is still enforced.
class AddR2StorageToImages < ActiveRecord::Migration[8.1]
  # Keep in step with ImageStore::Keys::FORMAT (a test asserts both agree).
  KEY_FORMAT = '^images/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.webp$'.freeze
  MAGIC = <<~SQL.squish.freeze
    SUBSTRING(image_content FROM 1 FOR 4) = '\\x52494646'::bytea AND SUBSTRING(image_content FROM 9 FOR 4) = '\\x57454250'::bytea
  SQL

  # table => [key column, content-type column]. The legacy bosses.art_content family has no content type (it is never read, only moved).
  PAIRS = {
    ship_images: %w[storage_key storage_content_type],
    boss_images: %w[storage_key storage_content_type],
    shop_items: %w[image_storage_key image_storage_content_type],
    slack_profiles: %w[picture_storage_key picture_storage_content_type]
  }.freeze

  def up
    PAIRS.each do |table, (key, content_type)|
      add_column table, key, :string, limit: 120
      add_column table, content_type, :string, limit: 40
      add_index table, key, unique: true, where: "#{key} IS NOT NULL"
    end
    add_column :bosses, :art_storage_key, :string, limit: 120
    add_index :bosses, :art_storage_key, unique: true, where: "art_storage_key IS NOT NULL"

    # Screenshots and boss pictures: "the bytes are in Postgres or in R2", and a key is whole (format, and its content type).
    %i[ship_images boss_images].each do |table|
      change_column_null table, :content, true
      add_validated_check table, "#{table}_stored_somewhere_check", "content IS NOT NULL OR storage_key IS NOT NULL"
      add_validated_check table, "#{table}_storage_key_check", pair_and_format("storage_key", "storage_content_type")
    end

    # Shop items: "no picture, or a whole one in Postgres and/or R2" (the old check demanded the bytea).
    remove_check_constraint :shop_items, name: "shop_items_image_check"
    add_validated_check :shop_items, "shop_items_image_check", <<~SQL.squish
      (image_content IS NULL AND image_storage_key IS NULL AND image_width IS NULL AND image_height IS NULL AND image_byte_size IS NULL AND image_sha256 IS NULL)
      OR ((image_content IS NOT NULL OR image_storage_key IS NOT NULL) AND image_width > 0 AND image_height > 0
          AND image_byte_size >= 1 AND image_byte_size <= 5000000 AND image_sha256::text ~ '^[0-9a-f]{64}$'
          AND (image_content IS NULL OR (octet_length(image_content) = image_byte_size AND #{MAGIC})))
    SQL
    add_validated_check :shop_items, "shop_items_image_storage_key_check", pair_and_format("image_storage_key", "image_storage_content_type")

    # Slack pictures: "a hash exists exactly when a picture exists somewhere".
    remove_check_constraint :slack_profiles, name: "slack_profiles_picture_pair_check"
    add_validated_check :slack_profiles, "slack_profiles_picture_pair_check", "(picture_sha256 IS NULL) = (picture IS NULL AND picture_storage_key IS NULL)"
    add_validated_check :slack_profiles, "slack_profiles_picture_storage_key_check",
                        "(#{pair_and_format('picture_storage_key', 'picture_storage_content_type')}) AND (picture_storage_key IS NULL OR picture_bytes IS NOT NULL)"

    add_validated_check :bosses, "bosses_art_storage_key_check", "art_storage_key IS NULL OR art_storage_key ~ '#{KEY_FORMAT}'"
  end

  def down
    stored = PAIRS.map { |table, (key, _)| "SELECT 1 FROM #{table} WHERE #{key} IS NOT NULL" } + [ "SELECT 1 FROM bosses WHERE art_storage_key IS NOT NULL" ]
    if select_value("SELECT EXISTS (#{stored.join(' UNION ALL ')})")
      raise ActiveRecord::IrreversibleMigration, "an image lives only in R2 (or has a key); run r2:restore and clear the keys before rolling this back"
    end

    remove_check_constraint :bosses, name: "bosses_art_storage_key_check"

    remove_check_constraint :slack_profiles, name: "slack_profiles_picture_storage_key_check"
    remove_check_constraint :slack_profiles, name: "slack_profiles_picture_pair_check"
    add_check_constraint :slack_profiles, "(picture IS NULL) = (picture_sha256 IS NULL)", name: "slack_profiles_picture_pair_check"

    remove_check_constraint :shop_items, name: "shop_items_image_storage_key_check"
    remove_check_constraint :shop_items, name: "shop_items_image_check"
    add_check_constraint :shop_items, <<~SQL.squish, name: "shop_items_image_check"
      image_content IS NULL AND image_width IS NULL AND image_height IS NULL AND image_byte_size IS NULL AND image_sha256 IS NULL
      OR image_content IS NOT NULL AND image_width > 0 AND image_height > 0 AND image_byte_size >= 1 AND image_byte_size <= 5000000
         AND octet_length(image_content) = image_byte_size AND image_sha256::text ~ '^[0-9a-f]{64}$' AND #{MAGIC}
    SQL

    %i[ship_images boss_images].each do |table|
      remove_check_constraint table, name: "#{table}_storage_key_check"
      remove_check_constraint table, name: "#{table}_stored_somewhere_check"
      change_column_null table, :content, false
    end

    remove_column :bosses, :art_storage_key
    PAIRS.each do |table, (key, content_type)|
      remove_column table, content_type
      remove_column table, key
    end
  end

  private

  # A key and its content type exist together, and a key has the format (and the one content type) we write.
  def pair_and_format(key, content_type)
    "(#{key} IS NULL) = (#{content_type} IS NULL) AND (#{key} IS NULL OR (#{key} ~ '#{KEY_FORMAT}' AND #{content_type} = 'image/webp'))"
  end

  # NOT VALID first, then VALIDATE: the same two steps a hand-run migration on a big table would take (the tables are small, and every
  # existing row already satisfies each constraint).
  def add_validated_check(table, name, expression)
    add_check_constraint table, expression, name: name, validate: false
    validate_check_constraint table, name: name
  end
end
