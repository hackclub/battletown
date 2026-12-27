require "test_helper"
require Rails.root.join("db/migrate/20261202171000_create_r2_deletions")
require Rails.root.join("db/migrate/20261202171100_add_r2_storage_to_images")
require_relative "../support/ships_test_support"

# The two R2 migrations are expand-only (production deploys from main and runs db:prepare while the previous release may still serve): rows written
# the way the previous release wrote them stay valid, nothing is dropped or nulled, and going back is refused while an image lives only in R2.
# PostgreSQL DDL is transactional: the test goes back with `down`, writes legacy rows with raw SQL, runs `up`, and everything rolls back at the end.
class R2MigrationTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include ShipImagesHelper

  MIGRATIONS = [ CreateR2Deletions, AddR2StorageToImages ].freeze
  MODELS = [ ShipImage, BossImage, ShopItem, SlackProfile, Boss, R2LegacyBossArt, R2Deletion ].freeze

  setup do
    migrate(:down)
    reset_models
  end

  # A statement prepared against a changed table must not fail the next test on this worker ("cached plan must not change result type").
  teardown { reset_models }

  def connection = ActiveRecord::Base.connection

  def migrate(direction)
    ordered = direction == :down ? MIGRATIONS.reverse : MIGRATIONS
    ActiveRecord::Migration.suppress_messages { ordered.each { |migration| migration.new.migrate(direction) } }
  ensure
    reset_models
  end

  # A statement prepared before a DDL change fails when it runs again against the changed table ("cached plan must not change result type"), and a
  # failed statement aborts the test's transaction: so the cached plans and the models' column lists are dropped after every change of the schema.
  def reset_models
    MODELS.each(&:reset_column_information)
    ActiveRecord::Base.connection_pool.connections.each(&:clear_cache!)
  end

  def columns(table) = connection.columns(table).map(&:name)

  def hex(bytes) = "'\\x#{bytes.unpack1('H*')}'::bytea"

  test "down really restores the old schema" do
    assert_not connection.table_exists?(:r2_deletions)
    assert_empty columns("ship_images") & %w[storage_key storage_content_type]
    assert_empty columns("shop_items") & %w[image_storage_key image_storage_content_type]
    assert_empty columns("slack_profiles") & %w[picture_storage_key picture_storage_content_type]
    assert_not_includes columns("bosses"), "art_storage_key"
    assert_equal false, connection.columns("ship_images").find { |column| column.name == "content" }.null
    assert_equal false, connection.columns("boss_images").find { |column| column.name == "content" }.null
  end

  test "up keeps every legacy row byte for byte, adds only empty columns, and legacy rows keep passing the constraints" do
    user = users(:onboarded)
    user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    project = make_project(user)
    (7..9).each { |day| code(user, Date.new(2026, 11, day), HOUR) }
    ship = submit_ship(project, submit: false)
    bytes = webp_bytes(8, 6)
    sha = Digest::SHA256.hexdigest(bytes)

    connection.execute("INSERT INTO ship_images (ship_id, user_id, position, content, width, height, byte_size, sha256, created_at) " \
                       "VALUES (#{ship.id}, #{user.id}, 1, #{hex(bytes)}, 8, 6, #{bytes.bytesize}, '#{sha}', now())")
    connection.execute("INSERT INTO boss_images (content, width, height, byte_size, sha256, alt, created_at, updated_at) " \
                       "VALUES (#{hex(bytes)}, 8, 6, #{bytes.bytesize}, '#{sha}', 'A boss', now(), now())")
    connection.execute("INSERT INTO shop_items (key, name, description, coins, tier, kind, position, active, image_content, image_width, image_height, image_byte_size, image_sha256, created_at, updated_at) " \
                       "VALUES ('legacy_item', 'Legacy', '', 5, 'shop', 'regular', 1, true, #{hex(bytes)}, 8, 6, #{bytes.bytesize}, '#{sha}', now(), now())")
    connection.execute("INSERT INTO slack_profiles (user_id, status, picture, picture_sha256, picture_bytes, created_at, updated_at) " \
                       "VALUES (#{user.id}, 'ok', #{hex(bytes)}, '#{sha}', #{bytes.bytesize}, now(), now())")
    before = %w[ship_images boss_images shop_items slack_profiles].to_h { |table| [ table, connection.select_rows("SELECT * FROM #{table} ORDER BY id") ] }

    migrate(:up)
    reset_models

    before.each do |table, rows|
      width = rows.first.size
      assert_equal rows, connection.select_rows("SELECT #{columns(table).first(width).join(', ')} FROM #{table} ORDER BY id"), "#{table} rows changed"
    end
    ImageStore::Slots.all.each do |slot|
      assert_equal 0, slot.model.where.not(slot.key => nil).count, "#{slot.table}: no row has a key yet"
    end
    assert_equal bytes, ShipImage.where(sha256: sha).pick(:content)
    assert_equal bytes, ShopItem.find_by!(key: "legacy_item").image_content
    assert_equal bytes, SlackProfile.find_by!(user_id: user.id).picture

    # An old pod running against the new schema: it never writes the new columns, and the relaxed constraints accept everything it writes.
    connection.execute("UPDATE shop_items SET image_content = NULL, image_width = NULL, image_height = NULL, image_byte_size = NULL, image_sha256 = NULL WHERE key = 'legacy_item'")
    connection.execute("UPDATE slack_profiles SET picture = NULL, picture_sha256 = NULL, picture_bytes = NULL WHERE user_id = #{user.id}")
    assert_nil SlackProfile.find_by!(user_id: user.id).picture_sha256
  end

  test "down refuses to run while an image lives only in R2, and runs when no row has a key" do
    migrate(:up)
    reset_models
    bytes = webp_bytes(8, 6)
    connection.execute("INSERT INTO boss_images (content, width, height, byte_size, sha256, storage_key, storage_content_type, alt, created_at, updated_at) " \
                       "VALUES (NULL, 8, 6, #{bytes.bytesize}, '#{Digest::SHA256.hexdigest(bytes)}', '#{ImageStore::Keys.generate(:boss)}', 'image/webp', 'A boss', now(), now())")

    error = assert_raises(ActiveRecord::IrreversibleMigration) { migrate(:down) }
    assert_match(/only in R2|has a key/, error.message)
    assert_includes columns("boss_images"), "storage_key", "nothing was dropped"

    connection.execute("DELETE FROM boss_images")
    migrate(:down)
    assert_not connection.table_exists?(:r2_deletions)
    migrate(:up) # and up again, to leave the schema as the other tests expect it
  end
end
