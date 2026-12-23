require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/bosses_helper"

# The expand-only R2 columns and constraints (db/migrate/20261202171100_add_r2_storage_to_images.rb): what Postgres still guarantees for a row whose
# bytes live in R2 (everything it can see: the key's shape, the sizes, the hash), and that every shape the old constraints accepted is still accepted.
class R2SchemaTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include BossesHelper

  def connection = ActiveRecord::Base.connection

  def key(kind = "ship") = "images/#{kind}/#{SecureRandom.uuid}.webp"

  def webp = webp_bytes(8, 6)

  # The position of a second or third screenshot (ship_images only; boss pictures have none).
  def at(position) = @table == "ship_images" ? { position: position } : {}

  def sha(bytes = webp) = Digest::SHA256.hexdigest(bytes)

  # A statement the database must refuse; the savepoint keeps the test's transaction usable.
  def refused(&block)
    assert_raises(ActiveRecord::StatementInvalid) { ActiveRecord::Base.transaction(requires_new: true, &block) }
  end

  def accepted(&block)
    ActiveRecord::Base.transaction(requires_new: true, &block).tap { |result| assert_not_nil result }
  end

  def insert(table, row)
    columns = row.keys.join(", ")
    values = row.values.map { |value| value.is_a?(String) && value.encoding == Encoding::BINARY ? "'\\x#{value.unpack1('H*')}'::bytea" : connection.quote(value) }.join(", ")
    # uncached: two identical INSERTs in a row must both reach the database (the query cache would answer the second from the first)
    connection.uncached { connection.select_value("INSERT INTO #{table} (#{columns}) VALUES (#{values}) RETURNING id") }.to_i
  end

  # --- ship screenshots and boss pictures -----------------------------------------------------------------------------------------------------

  def ship_image_row(**overrides)
    @user ||= users(:onboarded).tap { |user| user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1)) }
    @ship ||= begin
      project = make_project(@user)
      (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
      submit_ship(project, submit: false)
    end
    { ship_id: @ship.id, user_id: @user.id, position: 1, width: 8, height: 6, byte_size: 100, sha256: sha("x#{SecureRandom.hex(4)}"), created_at: Time.current }.merge(overrides)
  end

  def boss_image_row(**overrides)
    { alt: "A boss", width: 8, height: 6, byte_size: 100, sha256: sha("boss#{SecureRandom.hex(4)}"), created_at: Time.current, updated_at: Time.current }.merge(overrides)
  end

  { "ship_images" => :ship_image_row, "boss_images" => :boss_image_row }.each do |table, builder|
    test "#{table}: a row with a key and no bytes is accepted, and so is the old shape (bytes, no key)" do
      @table = table
      accepted { insert(table, send(builder, storage_key: key, storage_content_type: "image/webp")) }
      bytes = webp
      accepted { insert(table, send(builder, content: bytes, byte_size: bytes.bytesize, sha256: sha(bytes), **at(2))) }
      both = send(builder, content: bytes, byte_size: bytes.bytesize, sha256: sha("both"), storage_key: key, storage_content_type: "image/webp", **at(3))
      accepted { insert(table, both) } # a backfilled row: the bytes AND the key
    end

    test "#{table}: a row with neither bytes nor key is refused" do
      refused { insert(table, send(builder)) }
    end

    test "#{table}: the key has the exact format and always comes with its content type" do
      refused { insert(table, send(builder, storage_key: "images/ship/not-a-uuid.webp", storage_content_type: "image/webp")) }
      refused { insert(table, send(builder, storage_key: "../#{key}", storage_content_type: "image/webp")) }
      refused { insert(table, send(builder, storage_key: key.upcase, storage_content_type: "image/webp")) }
      refused { insert(table, send(builder, storage_key: key, storage_content_type: "image/png")) }
      refused { insert(table, send(builder, storage_key: key)) }
      refused { insert(table, send(builder, storage_content_type: "image/webp", content: webp, byte_size: webp.bytesize)) }
    end

    test "#{table}: a row in R2 still obeys the size and hash rules Postgres can see" do
      refused { insert(table, send(builder, storage_key: key, storage_content_type: "image/webp", byte_size: 0)) }
      refused { insert(table, send(builder, storage_key: key, storage_content_type: "image/webp", byte_size: 5_000_001)) }
      refused { insert(table, send(builder, storage_key: key, storage_content_type: "image/webp", sha256: "nope")) }
      refused { insert(table, send(builder, storage_key: key, storage_content_type: "image/webp", width: 0)) }
    end

    test "#{table}: bytes in Postgres are still checked against their size (and, for boss pictures, the WebP header)" do
      refused { insert(table, send(builder, content: webp, byte_size: webp.bytesize + 1)) }
      refused { insert(table, send(builder, content: "not a webp at all, no".b, byte_size: 21)) } if table == "boss_images"
    end

    test "#{table}: two rows cannot share one object, and rows without a key do not collide" do
      @table = table
      shared = key
      accepted { insert(table, send(builder, storage_key: shared, storage_content_type: "image/webp")) }
      refused { insert(table, send(builder, storage_key: shared, storage_content_type: "image/webp")) }
      bytes = webp
      accepted { insert(table, send(builder, content: bytes, byte_size: bytes.bytesize, sha256: sha(bytes + "1"), **at(2))) }
      accepted { insert(table, send(builder, content: bytes, byte_size: bytes.bytesize, sha256: sha(bytes + "2"), **at(3))) }
    end
  end

  # --- shop items ----------------------------------------------------------------------------------------------------------------------------

  def shop_row(**overrides)
    { key: "r2_#{SecureRandom.hex(4)}", name: "Raw", description: "", coins: 5, tier: "shop", kind: "regular", position: 1, active: true, created_at: Time.current, updated_at: Time.current }.merge(overrides)
  end

  def shop_picture(**overrides)
    bytes = webp
    { image_content: bytes, image_width: 8, image_height: 6, image_byte_size: bytes.bytesize, image_sha256: sha(bytes) }.merge(overrides)
  end

  test "shop_items: no picture, a bytea picture (the old shape), a picture in R2 and a picture in both are accepted" do
    accepted { insert("shop_items", shop_row) }
    accepted { insert("shop_items", shop_row(**shop_picture)) }
    accepted { insert("shop_items", shop_row(**shop_picture(image_content: nil), image_storage_key: key("shop"), image_storage_content_type: "image/webp")) }
    accepted { insert("shop_items", shop_row(**shop_picture, image_storage_key: key("shop"), image_storage_content_type: "image/webp")) }
  end

  test "shop_items: a picture is whole (all facts and the bytes somewhere), and the bytes in Postgres still have to be a WebP of the stated size" do
    refused { insert("shop_items", shop_row(image_width: 8)) }
    refused { insert("shop_items", shop_row(**shop_picture(image_content: nil))) } # facts but no bytes anywhere
    refused { insert("shop_items", shop_row(**shop_picture(image_byte_size: 5_000_001, image_content: nil), image_storage_key: key("shop"), image_storage_content_type: "image/webp")) }
    refused { insert("shop_items", shop_row(**shop_picture(image_byte_size: 1))) } # size does not match the bytes
    refused { insert("shop_items", shop_row(**shop_picture(image_content: "not a webp at all".b, image_byte_size: 17))) }
  end

  test "shop_items: the key shape and its content type are enforced, and one object belongs to one item" do
    refused { insert("shop_items", shop_row(**shop_picture(image_content: nil), image_storage_key: "nope", image_storage_content_type: "image/webp")) }
    refused { insert("shop_items", shop_row(**shop_picture(image_content: nil), image_storage_key: key("shop"))) }
    shared = key("shop")
    accepted { insert("shop_items", shop_row(**shop_picture(image_content: nil), image_storage_key: shared, image_storage_content_type: "image/webp")) }
    refused { insert("shop_items", shop_row(**shop_picture(image_content: nil), image_storage_key: shared, image_storage_content_type: "image/webp")) }
  end

  # --- shop option pictures (db/migrate/20261209070100_add_picture_to_shop_options.rb: the same two checks as shop_items) ------------------------

  def option_row(**overrides)
    group = ShopOptionGroup.find_or_create_by!(shop_item: ShopItem.find_by!(key: "tshirt"), key: "r2_schema") { |row| row.label = "R2 schema" }
    { shop_option_group_id: group.id, key: "r2_#{SecureRandom.hex(4)}", label: "Raw #{SecureRandom.hex(4)}", created_at: Time.current, updated_at: Time.current }.merge(overrides)
  end

  test "shop_options: no picture, a bytea picture, a picture in R2 and a picture in both are accepted" do
    accepted { insert("shop_options", option_row) }
    accepted { insert("shop_options", option_row(**shop_picture)) }
    accepted { insert("shop_options", option_row(**shop_picture(image_content: nil), image_storage_key: key("shop"), image_storage_content_type: "image/webp")) }
    accepted { insert("shop_options", option_row(**shop_picture, image_storage_key: key("shop"), image_storage_content_type: "image/webp")) }
  end

  test "shop_options: a picture is whole, the bytes in Postgres are a WebP of the stated size, the key has its shape, and one object belongs to one choice" do
    refused { insert("shop_options", option_row(image_width: 8)) }
    refused { insert("shop_options", option_row(**shop_picture(image_content: nil))) }
    refused { insert("shop_options", option_row(**shop_picture(image_byte_size: 5_000_001, image_content: nil), image_storage_key: key("shop"), image_storage_content_type: "image/webp")) }
    refused { insert("shop_options", option_row(**shop_picture(image_byte_size: 1))) }
    refused { insert("shop_options", option_row(**shop_picture(image_content: "not a webp at all".b, image_byte_size: 17))) }
    refused { insert("shop_options", option_row(**shop_picture(image_content: nil), image_storage_key: "nope", image_storage_content_type: "image/webp")) }
    refused { insert("shop_options", option_row(**shop_picture(image_content: nil), image_storage_key: key("shop"))) }
    shared = key("shop")
    accepted { insert("shop_options", option_row(**shop_picture(image_content: nil), image_storage_key: shared, image_storage_content_type: "image/webp")) }
    refused { insert("shop_options", option_row(**shop_picture(image_content: nil), image_storage_key: shared, image_storage_content_type: "image/webp")) }
  end

  # --- Slack pictures -----------------------------------------------------------------------------------------------------------------------

  def slack_row(user, **overrides)
    { user_id: user.id, status: "ok", display_name: "Raw", created_at: Time.current, updated_at: Time.current }.merge(overrides)
  end

  test "slack_profiles: a hash exists exactly when a picture exists, in Postgres or in R2" do
    users = [ users(:onboarded), users(:new_user) ]
    accepted { insert("slack_profiles", slack_row(users[0])) }
    other = User.create!(hca_uid: "ident!r2#{SecureRandom.hex(3)}", email: "r2#{SecureRandom.hex(3)}@example.com", display_name: "R2 Raw")
    bytes = webp
    accepted { insert("slack_profiles", slack_row(other, picture: bytes, picture_sha256: sha(bytes), picture_bytes: bytes.bytesize)) }
    third = User.create!(hca_uid: "ident!r2#{SecureRandom.hex(3)}", email: "r2#{SecureRandom.hex(3)}@example.com", display_name: "R2 Raw")
    accepted { insert("slack_profiles", slack_row(third, picture_sha256: sha(bytes), picture_bytes: bytes.bytesize, picture_storage_key: key("avatar"), picture_storage_content_type: "image/webp")) }
  end

  test "slack_profiles: a hash with no picture, a picture with no hash, or a key with no size is refused" do
    bytes = webp
    refused { insert("slack_profiles", slack_row(users(:onboarded), picture_sha256: sha(bytes), picture_bytes: bytes.bytesize)) }
    refused { insert("slack_profiles", slack_row(users(:onboarded), picture: bytes, picture_bytes: bytes.bytesize)) }
    refused { insert("slack_profiles", slack_row(users(:onboarded), picture_sha256: sha(bytes), picture_storage_key: key("avatar"), picture_storage_content_type: "image/webp")) }
    refused { insert("slack_profiles", slack_row(users(:onboarded), picture_sha256: sha(bytes), picture_bytes: 100_001, picture_storage_key: key("avatar"), picture_storage_content_type: "image/webp")) }
    refused { insert("slack_profiles", slack_row(users(:onboarded), picture_sha256: sha(bytes), picture_bytes: 10, picture_storage_key: "bad", picture_storage_content_type: "image/webp")) }
    refused { insert("slack_profiles", slack_row(users(:onboarded), picture_sha256: sha(bytes), picture_bytes: 10, picture_storage_key: key("avatar"))) }
  end

  # --- the legacy boss art and the outbox ------------------------------------------------------------------------------------------------------

  test "bosses: art_storage_key has the key format, and one object belongs to one boss" do
    first = make_boss(defeated_at: Time.utc(2026, 11, 20))
    second = make_boss
    good = key("boss")

    accepted { connection.execute("UPDATE bosses SET art_storage_key = #{connection.quote(good)} WHERE id = #{first.id}") }
    refused { connection.execute("UPDATE bosses SET art_storage_key = 'nope' WHERE id = #{second.id}") }
    refused { connection.execute("UPDATE bosses SET art_storage_key = #{connection.quote(good)} WHERE id = #{second.id}") }
  end

  test "r2_deletions: only a key in the image format, no negative attempts, and one pending row per object" do
    good = key
    accepted { insert("r2_deletions", { object_key: good }) }
    refused { insert("r2_deletions", { object_key: good }) }
    refused { insert("r2_deletions", { object_key: "images/ship/nope.webp" }) }
    refused { insert("r2_deletions", { object_key: key, attempts: -1 }) }

    connection.execute("UPDATE r2_deletions SET deleted_at = now() WHERE object_key = #{connection.quote(good)}")
    accepted { insert("r2_deletions", { object_key: good }) } # a finished row does not block enqueueing the same object again
  end

  test "r2_deletions holds no person: its columns are the key, counters and times" do
    assert_equal %w[attempts deleted_at enqueued_at id last_attempt_at last_error_code object_key], connection.columns("r2_deletions").map(&:name).sort
  end

  test "every storage key column in the schema belongs to a slot, and every slot's columns exist" do
    key_columns = connection.tables.flat_map { |table| connection.columns(table).map { |column| "#{table}.#{column.name}" } }.select { |name| name.match?(/storage_key\z/) }
    assert_equal ImageStore::Slots.all.map { |slot| "#{slot.table}.#{slot.key}" }.sort, key_columns.sort,
                 "a new *storage_key column needs an ImageStore::Slots entry (so backfill, sweep, privacy deletion and the admin counts cover it)"

    ImageStore::Slots.all.each do |slot|
      names = connection.columns(slot.table).map(&:name)
      assert_empty slot.columns - names, "#{slot.table} is missing #{slot.columns - names}"
      assert_includes names, slot.owner if slot.owner
    end
  end

  test "every slot with an owner cascades from users, so privacy deletion reaches it" do
    ImageStore::Slots.owned.each do |slot|
      fk = connection.foreign_keys(slot.table).find { |key| key.to_table == "users" && key.column == slot.owner }
      assert fk, "#{slot.table}.#{slot.owner} must reference users"
      assert_equal :cascade, fk.on_delete
    end
  end

  test "there is a unique partial index on every key column" do
    ImageStore::Slots.all.each do |slot|
      index = connection.indexes(slot.table).find { |candidate| candidate.columns == [ slot.key ] }
      assert index&.unique, "#{slot.table}.#{slot.key} needs a unique index"
      assert_match(/#{slot.key} IS NOT NULL/, index.where)
    end
  end
end
