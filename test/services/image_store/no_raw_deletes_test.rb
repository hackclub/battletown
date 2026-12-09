require "test_helper"

# Deleting or rewriting a row of an image table with delete_all, update_all, update_columns or insert_all skips the model's callbacks, and the callbacks
# (ImageStore::Backed) are what write the old object's key to the deletion outbox. Postgres cannot delete an R2 object, so a raw delete would leave
# the object behind for good (the sweeper would find it a day later, which is the backstop, not the plan). Rows go through the model
# (destroy, save) or ImageStore.delete_rows; a raw update must not touch a column that holds a picture or its key.
#
# This reads the source, line by line, so a chain split over several lines escapes it: the rule is a seat belt, not a proof.
class ImageStoreNoRawDeletesTest < ActiveSupport::TestCase
  MODELS = %w[ShipImage BossImage ShopItem ShopOption SlackProfile R2LegacyBossArt].freeze
  DELETES = /\.(delete_all|delete_by|destroy_all|delete)\b/
  RAW_WRITES = /\.(update_all|update_columns|update_column|upsert_all|upsert|insert_all|insert_all!|insert)\b/

  # Files that do it on purpose, and why.
  ALLOWED = {
    "app/services/image_store.rb" => "delete_rows: the one place that deletes image rows, after writing their keys to the outbox in the same transaction",
    "app/services/image_store/backfill.rb" => "sets a key on a row that still has its bytes (conditional UPDATE, bytes untouched)",
    "app/services/image_store/restore.rb" => "puts bytes back on a row that has a key and none"
  }.freeze

  def sources = Dir[Rails.root.join("{app,lib}/**/*.{rb,rake}")].sort

  def storage_columns
    ImageStore::Slots.all.flat_map { |slot| [ slot.content, slot.key, slot.content_type, slot.byte_size, slot.sha256 ].compact }.uniq
  end

  def offences
    pattern = /\b(#{MODELS.join('|')})\b/
    columns = /\b(#{storage_columns.join('|')})\b/
    sources.flat_map do |path|
      relative = Pathname.new(path).relative_path_from(Rails.root).to_s
      next [] if ALLOWED.key?(relative)

      File.readlines(path).each_with_index.filter_map do |line, index|
        code = line.sub(/#.*\z/, "")
        next unless code.match?(pattern)

        "#{relative}:#{index + 1}: #{line.strip}" if code.match?(DELETES) || (code.match?(RAW_WRITES) && code.match?(columns))
      end
    end
  end

  test "no code outside ImageStore deletes image rows raw or rewrites their picture columns raw" do
    assert_empty offences, "use ImageStore.delete_rows(scope) to delete image rows (it writes the object keys to the deletion outbox), or save the model"
  end

  test "the detector sees the patterns it is meant to see" do
    assert_match DELETES, "ShipImage.where(id: 1).delete_all"
    assert_match RAW_WRITES, "ShopItem.where(id: 1).update_all(image_content: nil)"
    assert_not_empty storage_columns
    assert_equal %w[app/services/image_store.rb app/services/image_store/backfill.rb app/services/image_store/restore.rb], ALLOWED.keys.sort
    assert ALLOWED.keys.all? { |path| Rails.root.join(path).exist? }, "an allowed file moved: update the list"
  end

  test "association deletes on a ship's images are covered too" do
    sources.each do |path|
      File.readlines(path).each_with_index do |line, index|
        code = line.sub(/#.*\z/, "")
        assert_no_match(/\bimages\.(delete_all|destroy_all|delete)\b/, code, "#{path}:#{index + 1}: delete a ship's images through ImageStore.delete_rows")
      end
    end
  end
end
