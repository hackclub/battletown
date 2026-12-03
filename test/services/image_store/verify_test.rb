require "test_helper"
require_relative "../../support/r2_rows_helper"

class ImageStoreVerifyTest < ActiveSupport::TestCase
  include R2RowsHelper

  setup { r2_fast_timeouts }

  def verify(slot, **options) = ImageStore::Verify.call(slot.table, slot, **options)

  test "rows with a good object are ok, and nothing is written" do
    Array.new(2) { |index| both_row(ImageStore::Slots::BOSS, index + 1) }
    before = BossImage.order(:id).pluck(:id, :storage_key, :sha256)
    puts_before = @r2.counts.fetch("PUT", 0)

    result = verify(ImageStore::Slots::BOSS)

    assert_equal [ 2, 2 ], [ result.checked, result.ok ]
    assert_equal before, BossImage.order(:id).pluck(:id, :storage_key, :sha256)
    assert_equal [ 2, 0, puts_before ], [ @r2.counts.fetch("HEAD"), @r2.counts.fetch("GET", 0), @r2.counts.fetch("PUT", 0) ], "HEAD only: no body read, nothing written"
  end

  test "a missing object, a wrong size and a wrong hash are each counted" do
    gone = both_row(ImageStore::Slots::SHOP, 3)
    wrong_size = both_row(ImageStore::Slots::SHOP, 4)
    wrong_sha = both_row(ImageStore::Slots::SHOP, 5)
    both_row(ImageStore::Slots::SHOP, 6)
    @r2.delete_directly(gone.key)
    @r2.put_directly(wrong_size.key, wrong_size.bytes + "x", metadata: { "sha256" => wrong_size.sha })
    @r2.put_directly(wrong_sha.key, wrong_sha.bytes, metadata: { "sha256" => "0" * 64 })

    result = verify(ImageStore::Slots::SHOP)

    assert_equal [ 4, 1, 1, 1, 1 ], [ result.checked, result.missing, result.size_mismatch, result.sha_mismatch, result.ok ]
  end

  test "an object without the hash in its metadata is counted no_sha by a quick check, and proven by FULL" do
    row = both_row(ImageStore::Slots::AVATAR, 7)
    @r2.put_directly(row.key, row.bytes) # no metadata

    assert_equal [ 1, 0 ], [ verify(ImageStore::Slots::AVATAR).no_sha, verify(ImageStore::Slots::AVATAR).ok ]
    full = verify(ImageStore::Slots::AVATAR, full: true)
    assert_equal [ 1, 0 ], [ full.ok, full.no_sha ]
  end

  test "FULL reads every object back and hashes it: same size but different bytes is caught" do
    row = both_row(ImageStore::Slots::BOSS, 8)
    other = r2_webp(9)
    @r2.put_directly(row.key, other.byteslice(0, row.bytes.bytesize).ljust(row.bytes.bytesize, "\0".b), metadata: { "sha256" => row.sha })

    assert_equal 1, verify(ImageStore::Slots::BOSS).ok, "the metadata and size agree, so a quick check cannot tell"
    assert_equal 1, verify(ImageStore::Slots::BOSS, full: true).sha_mismatch
  end

  test "rows without a key are not checked, and R2 failures are counted and stop the run after five in a row" do
    pg_row(ImageStore::Slots::BOSS, 10)
    Array.new(7) { |index| both_row(ImageStore::Slots::BOSS, 20 + index) }
    @r2.fail_all(:head, status: 503)

    result = verify(ImageStore::Slots::BOSS)

    assert result.stopped
    assert_equal 5, result.failed
  end
end
