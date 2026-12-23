require "test_helper"
require_relative "../../support/r2_rows_helper"

class ImageStoreBackfillTest < ActiveSupport::TestCase
  include R2RowsHelper

  setup { r2_fast_timeouts }

  def run_backfill(slot, **options) = ImageStore::Backfill.call(slot.table, slot, **options)

  # --- every table ----------------------------------------------------------------------------------------------------------------------------

  SLOTS.each do |slot|
    test "#{slot.table}: apply moves every Postgres row to R2, keeps the bytes, and the object is the same picture with its hash in the metadata" do
      rows = Array.new(3) { |index| pg_row(slot, 10 + index) }

      result = run_backfill(slot, apply: true)

      assert_equal 3, result.moved
      assert_equal 0, result.remaining
      rows.each do |row|
        key, bytes_present = state(row)
        assert_match ImageStore::Keys::FORMAT, key
        assert bytes_present, "the Postgres copy is never touched"
        assert_equal row.bytes, bytes_of(row)
        assert_equal row.bytes, @r2.objects.fetch(key)[:body]
        assert_equal row.sha, @r2.objects.fetch(key)[:metadata]["sha256"]
        assert_equal "image/webp", @r2.objects.fetch(key)[:content_type]
      end
      assert_equal 3, @r2.keys.size
      if slot.content_type
        assert_equal [ "image/webp" ], slot.model.where(id: rows.map(&:id)).pluck(slot.content_type).uniq
      end
    end

    test "#{slot.table}: a second run changes nothing and makes no request" do
      Array.new(2) { |index| pg_row(slot, 20 + index) }
      run_backfill(slot, apply: true)
      keys = @r2.keys
      requests = @r2.request_count

      again = run_backfill(slot, apply: true)

      assert_equal 0, again.moved
      assert_equal 0, again.remaining
      assert_equal keys, @r2.keys
      assert_equal requests, @r2.request_count
    end
  end

  # --- dry run --------------------------------------------------------------------------------------------------------------------------------

  test "a dry run counts and writes nothing: no request to R2, no key set" do
    rows = [ pg_row(ImageStore::Slots::BOSS, 1), pg_row(ImageStore::Slots::BOSS, 2) ]
    both_row(ImageStore::Slots::BOSS, 3)
    requests = @r2.request_count

    result = run_backfill(ImageStore::Slots::BOSS)

    assert_equal [ false, 2, 0 ], [ result.applied, result.to_move, result.moved ]
    assert_equal 1, result.already_in_r2
    assert_equal rows.sum { |row| row.bytes.bytesize }, result.bytes
    assert_equal requests, @r2.request_count
    assert(rows.all? { |row| state(row).first.nil? })
  end

  test "a dry run works without R2 being configured" do
    pg_row(ImageStore::Slots::SHOP, 1)
    ENV.delete("R2_BUCKET")
    ImageStore.reset!

    assert_equal 1, run_backfill(ImageStore::Slots::SHOP).to_move
  end

  test "the dry run counts rows whose stored size disagrees with their bytes (a Slack picture has no such database check)" do
    pg_row(ImageStore::Slots::AVATAR, 4)
    bad = pg_row(ImageStore::Slots::AVATAR, 5)
    SlackProfile.where(id: bad.id).update_all(picture_bytes: bad.bytes.bytesize + 1)

    result = run_backfill(ImageStore::Slots::AVATAR)

    assert_equal [ 2, 1 ], [ result.to_move, result.corrupt ]
  end

  # --- unhappy rows ---------------------------------------------------------------------------------------------------------------------------

  test "a row whose bytes do not match its own hash is counted corrupt and never copied" do
    good = pg_row(ImageStore::Slots::BOSS, 5)
    bad = pg_row(ImageStore::Slots::BOSS, 6)
    other = ImageStore::Slots::BOSS.model.where(id: bad.id)
    # A different picture of the SAME size under the old hash: the size check passes, the hash check must not.
    swapped = r2_webp(7)
    swapped = swapped.byteslice(0, bad.bytes.bytesize).ljust(bad.bytes.bytesize, "\0".b) # same length, different bytes
    other.update_all(content: swapped.b)

    result = run_backfill(ImageStore::Slots::BOSS, apply: true)

    assert_equal [ 1, 1, 0 ], [ result.moved, result.corrupt, result.remaining - 1 ]
    assert_nil state(bad).first
    assert_not_nil state(good).first
    assert_equal 1, @r2.keys.size
  end

  test "bytes that are not a WebP are counted corrupt (put refuses them) and nothing is written" do
    row = pg_row(ImageStore::Slots::SHIP, 8)
    junk = "not a webp at all".b
    ShipImage.where(id: row.id).update_all(content: junk, byte_size: junk.bytesize, sha256: Digest::SHA256.hexdigest(junk)) # ship_images has no magic-byte check

    result = run_backfill(ImageStore::Slots::SHIP, apply: true)

    assert_equal [ 0, 1 ], [ result.moved, result.corrupt ]
    assert_empty @r2.keys
  end

  test "a put that fails leaves the row unmoved, counts it failed and carries on with the others" do
    rows = Array.new(3) { |index| pg_row(ImageStore::Slots::BOSS, 30 + index) }
    @r2.fail(:put, status: 500, times: 3) # the batch profile tries three times: the whole first row fails

    result = run_backfill(ImageStore::Slots::BOSS, apply: true)

    assert_equal [ 2, 1, 1 ], [ result.moved, result.failed, result.remaining ]
    assert_equal 1, rows.count { |row| state(row).first.nil? }
    assert_equal 2, @r2.keys.size
  end

  test "five R2 failures in a row stop the run" do
    Array.new(8) { |index| pg_row(ImageStore::Slots::BOSS, 40 + index) }
    @r2.fail_all(:put, status: 503)

    result = run_backfill(ImageStore::Slots::BOSS, apply: true)

    assert result.stopped
    assert_equal 5, result.failed
    assert_equal [ 0, 8 ], [ result.moved, result.remaining ]
  end

  test "a verification mismatch (the HEAD does not agree) deletes the object, leaves the row untouched and counts it" do
    row = pg_row(ImageStore::Slots::BOSS, 9)
    @r2.corrupt(:put) # stores the object but answers with the ETag of other bytes: put raises, the object is a stray

    stray = run_backfill(ImageStore::Slots::BOSS, apply: true)
    assert_equal [ 0, 1 ], [ stray.moved, stray.failed ]

    @r2.clear_failures
    @r2.reset! # forget the stray; now the object is fine but its metadata hash is wrong
    hooks = { after_put: ->(_id) { @r2.objects.each_key { |key| @r2.put_directly(key, @r2.objects[key][:body], metadata: { "sha256" => "0" * 64 }) } } }
    result = run_backfill(ImageStore::Slots::BOSS, apply: true, hooks: hooks)

    assert_equal [ 0, 1, 1 ], [ result.moved, result.verify_failed, result.remaining ]
    assert_nil state(row).first
    assert_empty @r2.keys, "the object that failed verification was deleted again"
  end

  test "a HEAD that finds a different size also fails verification" do
    row = pg_row(ImageStore::Slots::SHOP, 11)
    hooks = { after_put: ->(_id) { @r2.objects.each_key { |key| @r2.put_directly(key, @r2.objects[key][:body] + "x", metadata: { "sha256" => row.sha }) } } }

    result = run_backfill(ImageStore::Slots::SHOP, apply: true, hooks: hooks)

    assert_equal [ 0, 1 ], [ result.moved, result.verify_failed ]
    assert_nil state(row).first
  end

  # --- resume ---------------------------------------------------------------------------------------------------------------------------------

  test "LIMIT stops after that many rows moved, and the next run resumes with the rest" do
    rows = Array.new(5) { |index| pg_row(ImageStore::Slots::BOSS, 50 + index) }

    first = run_backfill(ImageStore::Slots::BOSS, apply: true, limit: 2, batch: 2)
    assert_equal [ 2, 3 ], [ first.moved, first.remaining ]
    assert_equal rows.first(2).map(&:id), BossImage.where.not(storage_key: nil).order(:id).pluck(:id)

    second = run_backfill(ImageStore::Slots::BOSS, apply: true, batch: 2)
    assert_equal [ 3, 0 ], [ second.moved, second.remaining ]
    assert_equal 5, @r2.keys.size
  end

  test "a run interrupted between the put and the update changes nothing in the database; a rerun finishes, and the stray object is a sweep candidate" do
    row = pg_row(ImageStore::Slots::BOSS, 60)
    boom = Class.new(StandardError)

    assert_raises(boom) { run_backfill(ImageStore::Slots::BOSS, apply: true, hooks: { before_update: ->(_id) { raise boom } }) }

    assert_nil state(row).first
    assert_equal 1, @r2.keys.size
    stray = @r2.keys.first

    assert_equal 1, run_backfill(ImageStore::Slots::BOSS, apply: true).moved
    assert_equal 2, @r2.keys.size

    sweep = ImageStore::Sweep.call(now: 25.hours.from_now)
    assert_equal [ 2, 1 ], [ sweep.listed, sweep.orphans ]
    assert_not_equal stray, state(row).first
  end

  # --- the table argument ---------------------------------------------------------------------------------------------------------------------

  test "bosses_art reports how many of its pictures are already in the boss library" do
    legacy = pg_row(ImageStore::Slots::LEGACY, 70)
    pg_row(ImageStore::Slots::LEGACY, 71)
    BossImage.create!(content: legacy.bytes, width: 8, height: 6, byte_size: legacy.bytes.bytesize, sha256: legacy.sha, alt: "Same picture")

    dry = run_backfill(ImageStore::Slots::LEGACY)
    assert_equal [ 2, 1 ], [ dry.to_move, dry.duplicates_of_library ]

    applied = run_backfill(ImageStore::Slots::LEGACY, apply: true)
    assert_equal 2, applied.moved, "it still moves every row, duplicates included"
    assert_nil run_backfill(ImageStore::Slots::BOSS).duplicates_of_library
  end

  test "an update of the Boss through the model is unaffected by the new art_storage_key column" do
    id = make_boss(ended_at: Time.utc(2026, 11, 14)).id
    assert_not_includes Boss.column_names, "art_storage_key"
    assert_includes R2LegacyBossArt.column_names, "art_storage_key"
    assert Boss.find(id)
  end
end
