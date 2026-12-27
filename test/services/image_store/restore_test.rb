require "test_helper"
require_relative "../../support/r2_rows_helper"

class ImageStoreRestoreTest < ActiveSupport::TestCase
  include R2RowsHelper

  setup { r2_fast_timeouts }

  def restore(slot, **options) = ImageStore::Restore.call(slot.table, slot, **options)

  [ ImageStore::Slots::SHIP, ImageStore::Slots::BOSS, ImageStore::Slots::SHOP, ImageStore::Slots::AVATAR ].each do |slot|
    test "#{slot.table}: a dry run counts the R2-only rows and changes nothing; apply copies the picture back into Postgres, keeps the key, and the row passes its constraints" do
      rows = Array.new(2) { |index| r2_row(slot, 10 + index) }
      pg_only = pg_row(slot, 12)
      requests = @r2.request_count

      dry = restore(slot)
      assert_equal [ false, 2 ], [ dry.applied, dry.to_restore ]
      assert_equal requests, @r2.request_count
      assert(rows.all? { |row| bytes_of(row).nil? })

      applied = restore(slot, apply: true)

      assert_equal [ 2, 0 ], [ applied.restored, applied.to_restore ]
      rows.each do |row|
        assert_equal row.bytes, bytes_of(row)
        assert_equal row.key, state(row).first, "reads still follow the key"
      end
      assert_equal pg_only.bytes, bytes_of(pg_only)
      assert_equal 0, restore(slot, apply: true).restored, "a second run has nothing left to do"
    end
  end

  test "an object whose bytes do not match the row's hash is counted corrupt and the row is left alone" do
    row = r2_row(ImageStore::Slots::BOSS, 1)
    other = r2_webp(2)
    @r2.put_directly(row.key, other.byteslice(0, row.bytes.bytesize).ljust(row.bytes.bytesize, "\0".b), metadata: { "sha256" => row.sha })

    result = restore(ImageStore::Slots::BOSS, apply: true)

    assert_equal [ 0, 1 ], [ result.restored, result.corrupt ]
    assert_nil bytes_of(row)
  end

  test "a missing object is counted missing; an R2 outage is counted failed and stops after five" do
    gone = r2_row(ImageStore::Slots::SHOP, 3, object: false)
    assert_equal 1, restore(ImageStore::Slots::SHOP, apply: true).missing
    assert_nil bytes_of(gone)

    Array.new(7) { |index| r2_row(ImageStore::Slots::BOSS, 30 + index) }
    @r2.fail_all(:get, status: 503)
    result = restore(ImageStore::Slots::BOSS, apply: true)
    assert result.stopped
    assert_equal 5, result.failed
  end

  test "a writer that got there first wins: a row that gained bytes meanwhile is left as it is" do
    row = r2_row(ImageStore::Slots::BOSS, 4)
    fresh = r2_webp(5)
    stub_method(ImageStore, :get, lambda do |*args, **kwargs|
      BossImage.where(id: row.id).update_all(content: fresh, byte_size: fresh.bytesize, sha256: Digest::SHA256.hexdigest(fresh), storage_key: nil, storage_content_type: nil)
      @r2.objects.fetch(args.first)[:body]
    end) do
      result = restore(ImageStore::Slots::BOSS, apply: true)
      assert_equal [ 0, 1 ], [ result.restored, result.raced ]
    end
    assert_equal fresh, bytes_of(row)
  end
end
