require_relative "r2_stub_helper"
require_relative "ships_test_support"
require_relative "bosses_helper"

# Rows of each image table with a real picture, for the maintenance tasks (backfill, verify, restore, sweep, stats). `pg_row(slot, seed)` makes a row
# whose picture is in Postgres only (bytes, no key: what exists today); `r2_row` makes one that lives in R2 only (a key, no bytes) with its object in
# the stub; `both_row` is a backfilled one. Each returns a Row with the bytes, so a test can compare them.
module R2RowsHelper
  extend ActiveSupport::Concern

  included do
    include R2StubHelper
    include ShipsTestSupport
    include BossesHelper
  end

  Row = Struct.new(:slot, :id, :bytes, :sha, :key, keyword_init: true)

  SLOTS = ImageStore::Slots.all.freeze

  def a_ship_for_images
    @images_ship ||= begin
      user = users(:onboarded)
      user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
      project = make_project(user)
      (7..9).each { |day| code(user, Date.new(2026, 11, day), ShipsTestSupport::HOUR) }
      submit_ship(project, submit: false)
    end
  end

  # A row with the picture in Postgres only.
  def pg_row(slot, seed = rand(1..250))
    bytes = r2_webp(seed)
    sha = Digest::SHA256.hexdigest(bytes)
    id =
      case slot
      when ImageStore::Slots::SHIP
        ship = a_ship_for_images
        position = ((ShipImage.where(ship_id: ship.id).maximum(:position) || 0) + 1)
        ShipImage.create!(ship: ship, user: ship.user, position: position, content: bytes, byte_size: bytes.bytesize, width: 8, height: 6, sha256: sha).id
      when ImageStore::Slots::BOSS
        BossImage.create!(content: bytes, width: 8, height: 6, byte_size: bytes.bytesize, sha256: sha, alt: "A boss").id
      when ImageStore::Slots::SHOP
        item = ShopItem.where(image_content: nil, image_storage_key: nil).order(:id).first
        item.update_columns(image_content: bytes, image_width: 8, image_height: 6, image_byte_size: bytes.bytesize, image_sha256: sha)
        item.id
      when ImageStore::Slots::OPTION
        group = ShopOptionGroup.find_or_create_by!(shop_item: ShopItem.find_by!(key: "tshirt"), key: "r2_rows") { |row| row.label = "R2 rows" }
        option = ShopOption.create!(group: group, key: "r2_#{seed}", label: "Choice #{seed}")
        option.update_columns(image_content: bytes, image_width: 8, image_height: 6, image_byte_size: bytes.bytesize, image_sha256: sha)
        option.id
      when ImageStore::Slots::AVATAR
        user = User.create!(hca_uid: "r2-row-#{SecureRandom.hex(6)}", display_name: "Row #{seed}")
        SlackProfile.create!(user: user, display_name: "Row", status: "ok", picture: bytes, picture_bytes: bytes.bytesize, picture_sha256: sha).id
      when ImageStore::Slots::LEGACY
        id = make_boss(ended_at: Time.utc(2026, 11, 14), number: (Boss.maximum(:number) || 0) + 1).id
        R2LegacyBossArt.where(id: id).update_all(art_content: bytes, art_width: 8, art_height: 6, art_byte_size: bytes.bytesize, art_sha256: sha)
        id
      end
    Row.new(slot: slot, id: id, bytes: bytes, sha: sha)
  end

  # Sets the key on a row (the picture is also in the stub when `object: true`): a backfilled row keeps its bytes, an R2-only one loses them.
  def r2_row(slot, seed = rand(1..250), keep_bytes: false, object: true)
    row = pg_row(slot, seed)
    row.key = ImageStore::Keys.generate(slot.kind)
    @r2.put_directly(row.key, row.bytes, metadata: { "sha256" => row.sha }) if object
    changes = { slot.key => row.key }
    changes[slot.content_type] = "image/webp" if slot.content_type
    changes[slot.content] = nil unless keep_bytes
    slot.model.where(id: row.id).update_all(changes)
    row
  end

  def both_row(slot, seed = rand(1..250), **options) = r2_row(slot, seed, keep_bytes: true, **options)

  # [key, content present?] of a row, read without loading anything else.
  def state(row) = row.slot.model.where(id: row.id).pick(row.slot.key, Arel.sql("#{row.slot.content} IS NOT NULL"))

  def bytes_of(row) = row.slot.model.where(id: row.id).pick(row.slot.content)&.b
end
