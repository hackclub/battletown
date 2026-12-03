require "test_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/bosses_helper"

class ImageStoreDeletionsTest < ActiveSupport::TestCase
  include R2StubHelper
  include ShipsTestSupport
  include BossesHelper

  setup { r2_fast_timeouts }

  def key(kind = :ship) = ImageStore::Keys.generate(kind)

  # A boss picture row in R2 only (no bytes), the way a flag-on upload leaves it.
  def r2_boss_image(stored = r2_put_picture(:boss, rand(1..250)))
    BossImage.create!(content: nil, storage_key: stored.key, storage_content_type: stored.content_type, width: 8, height: 6, byte_size: stored.byte_size, sha256: stored.sha256, alt: "A boss")
  end

  # A screenshot row in R2 only for `ship`.
  def r2_ship_image(ship, position = 1)
    stored = r2_put_picture(:ship, 100 + position)
    ShipImage.create!(ship: ship, user: ship.user, position: position, content: nil, storage_key: stored.key, storage_content_type: stored.content_type, width: 8, height: 6,
                      byte_size: stored.byte_size, sha256: stored.sha256)
  end

  def a_ship
    user = users(:onboarded)
    user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    project = make_project(user)
    (7..9).each { |day| code(user, Date.new(2026, 11, day), HOUR) }
    submit_ship(project, submit: false)
  end

  # --- the outbox ---------------------------------------------------------------------------------------------------------------------------

  test "enqueue writes the keys once, and writing the same key twice is harmless" do
    keys = [ key, key ]
    assert_equal 2, ImageStore::Deletions.enqueue(keys)
    assert_equal 0, ImageStore::Deletions.enqueue(keys)
    assert_equal 1, ImageStore::Deletions.enqueue([ keys.first, key ])
    assert_equal 3, R2Deletion.pending.count
    assert_equal 0, ImageStore::Deletions.enqueue([])
    assert_equal 0, ImageStore::Deletions.enqueue([ nil ])
  end

  test "enqueue refuses anything that is not an image key" do
    assert_raises(ArgumentError) { ImageStore::Deletions.enqueue([ "images/ship/nope.webp" ]) }
    assert_raises(ArgumentError) { ImageStore::Deletions.enqueue([ "../#{key}" ]) }
    assert_equal 0, R2Deletion.count
  end

  test "enqueue happens inside the caller's transaction, so a rollback takes it back" do
    ActiveRecord::Base.transaction(requires_new: true) do
      ImageStore::Deletions.enqueue([ key ])
      raise ActiveRecord::Rollback
    end
    assert_equal 0, R2Deletion.count
  end

  test "the outbox row holds the key and counters only" do
    ImageStore::Deletions.enqueue([ key ])
    assert_equal %w[attempts deleted_at enqueued_at id last_attempt_at last_error_code object_key], R2Deletion.column_names.sort
  end

  # --- drain --------------------------------------------------------------------------------------------------------------------------------

  test "drain deletes the objects, stamps the rows and leaves nothing pending" do
    stored = [ r2_put_picture(:ship, 1), r2_put_picture(:boss, 2) ]
    ImageStore::Deletions.enqueue(stored.map(&:key))

    result = ImageStore::Deletions.drain

    assert_equal [ 2, 0, 0, 0 ], result.to_h.values
    assert_empty @r2.keys
    assert_equal 0, R2Deletion.pending.count
    assert_equal [ 1, 1 ], R2Deletion.finished.pluck(:attempts)
    assert(R2Deletion.finished.all? { |row| row.deleted_at && row.last_error_code.nil? })
    assert_equal [ 0, 0, 0, 0 ], ImageStore::Deletions.drain.to_h.values, "a second drain finds nothing"
  end

  test "an object that is already gone counts as deleted" do
    ImageStore::Deletions.enqueue([ key ])
    assert_equal 1, ImageStore::Deletions.drain.done
  end

  test "a failing delete stays pending with its attempts and error code, is not retried at once, and is retried later until it works" do
    stored = r2_put_picture
    ImageStore::Deletions.enqueue([ stored.key ])
    @r2.fail_all(:delete, status: 500)
    now = Time.utc(2026, 12, 2, 12)

    result = ImageStore::Deletions.drain(now: now)
    assert_equal 1, result.failed
    row = R2Deletion.pending.sole
    assert_equal 1, row.attempts
    assert_equal "server", row.last_error_code
    assert_nil row.deleted_at
    assert_equal [ stored.key ], @r2.keys

    assert_equal 0, ImageStore::Deletions.drain(now: now + 30.seconds).failed, "the pause after a failure has not passed"
    assert_equal 1, R2Deletion.pending.sole.attempts
    assert_equal 1, ImageStore::Deletions.drain(now: now + 2.minutes).failed
    assert_equal 2, R2Deletion.pending.sole.attempts

    @r2.clear_failures
    result = ImageStore::Deletions.drain(now: now + 3.hours)
    assert_equal 1, result.done
    assert_empty @r2.keys
    assert_equal 0, R2Deletion.pending.count
  end

  test "the pause between retries grows to at most an hour" do
    ImageStore::Deletions.enqueue([ key ])
    row = R2Deletion.pending.sole
    row.update_columns(attempts: 9, last_attempt_at: Time.utc(2026, 12, 2, 12))
    assert_empty ImageStore::Deletions.due_scope(Time.utc(2026, 12, 2, 12, 59)).to_a
    assert_equal [ row ], ImageStore::Deletions.due_scope(Time.utc(2026, 12, 2, 13, 1)).to_a
  end

  test "without R2 configured nothing is touched: the rows stay pending and are reported as skipped" do
    ImageStore::Deletions.enqueue([ key, key ])
    ENV.delete("R2_BUCKET")

    result = ImageStore::Deletions.drain

    assert_equal [ 0, 0, 0, 2 ], result.to_h.values
    assert_equal 2, R2Deletion.pending.count
    assert_equal 0, @r2.request_count
  end

  test "an object some row still uses is never deleted: the deletion is cancelled and logged" do
    image = r2_boss_image
    ImageStore::Deletions.enqueue([ image.storage_key ])

    log = r2_capture_log { @result = ImageStore::Deletions.drain }

    assert_equal [ 0, 0, 1, 0 ], @result.to_h.values
    assert_equal [ image.storage_key ], @r2.keys, "the object is still there"
    assert_equal "cancelled", R2Deletion.sole.last_error_code
    assert_equal 0, R2Deletion.pending.count
    assert_includes log, "refused to delete an object that a row still uses"
    assert_not_includes log, image.storage_key
  end

  test "the legacy boss art key counts as a reference too" do
    key = key(:boss)
    boss = make_boss
    ActiveRecord::Base.connection.execute("UPDATE bosses SET art_storage_key = #{ActiveRecord::Base.connection.quote(key)} WHERE id = #{boss.id}")
    ImageStore::Deletions.enqueue([ key ])

    assert_equal 1, ImageStore::Deletions.drain.cancelled
  end

  test "drain stops at its limit and its time budget" do
    5.times { ImageStore::Deletions.enqueue([ key ]) }
    assert_equal 2, ImageStore::Deletions.drain(limit: 2).done
    assert_equal 3, R2Deletion.pending.count
    assert_equal 0, ImageStore::Deletions.drain(budget_seconds: -1).done
  end

  test "drain_later queues the drain job" do
    ImageStore::Deletions.drain_later
    assert_enqueued_jobs 1, only: ImageStore::DrainJob
  end

  test "drain_later inside a transaction waits for the commit, and a rollback queues nothing" do
    assert_no_enqueued_jobs do
      ActiveRecord::Base.transaction(requires_new: true) do
        ImageStore::Deletions.drain_later
        raise ActiveRecord::Rollback
      end
    end

    assert_enqueued_jobs 1, only: ImageStore::DrainJob do
      ActiveRecord::Base.transaction(requires_new: true) do
        ImageStore::Deletions.drain_later
        assert_no_enqueued_jobs only: ImageStore::DrainJob
      end
    end
  end

  test "the drain job drains, and never raises" do
    stored = r2_put_picture
    ImageStore::Deletions.enqueue([ stored.key ])
    ImageStore::DrainJob.perform_now
    assert_empty @r2.keys

    stub_method(ImageStore::Deletions, :drain, ->(**) { raise "boom" }) { assert_nothing_raised { ImageStore::DrainJob.perform_now } }
  end

  test "prune removes only finished rows older than 14 days" do
    ImageStore::Deletions.enqueue([ key, key, key ])
    old, recent, pending = R2Deletion.order(:id).to_a
    old.update_columns(deleted_at: 15.days.ago)
    recent.update_columns(deleted_at: 13.days.ago)

    assert_equal 1, ImageStore::Deletions.prune
    assert_equal [ recent.id, pending.id ].sort, R2Deletion.pluck(:id).sort
  end

  test "pending_stats counts pending, stuck and the age of the oldest in minutes" do
    assert_equal({ pending: 0, stuck: 0, oldest_minutes: nil }, ImageStore::Deletions.pending_stats)
    ImageStore::Deletions.enqueue([ key, key ])
    R2Deletion.order(:id).first.update_columns(enqueued_at: 90.minutes.ago, attempts: 10)

    assert_equal({ pending: 2, stuck: 1, oldest_minutes: 90 }, ImageStore::Deletions.pending_stats)
  end

  # --- rows ---------------------------------------------------------------------------------------------------------------------------------

  test "delete_rows deletes the rows like delete_all and enqueues the keys of the R2 ones only" do
    ship = a_ship
    keyed = r2_ship_image(ship, 1)
    bytes = webp_bytes(8, 6)
    ShipImage.create!(ship: ship, user: ship.user, position: 2, content: bytes, width: 8, height: 6, byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes))

    assert_equal 2, ImageStore.delete_rows(ShipImage.where(ship_id: ship.id))

    assert_equal 0, ShipImage.where(ship_id: ship.id).count
    assert_equal [ keyed.storage_key ], R2Deletion.pending.pluck(:object_key)
    assert_equal 0, ImageStore.delete_rows(ShipImage.where(ship_id: ship.id))
  end

  test "delete_rows rolls its outbox rows back with the deletion" do
    ship = a_ship
    image = r2_ship_image(ship)
    ActiveRecord::Base.transaction(requires_new: true) do
      ImageStore.delete_rows(ShipImage.where(id: image.id))
      raise ActiveRecord::Rollback
    end

    assert ShipImage.exists?(image.id)
    assert_equal 0, R2Deletion.count
  end

  test "enqueue_for_users writes the keys of a person's screenshots and Slack picture, and count_for_users says the same number without writing" do
    ship = a_ship
    user = ship.user
    first = r2_ship_image(ship, 1)
    second = r2_ship_image(ship, 2)
    avatar = r2_put_picture(:avatar, 7)
    SlackProfile.create!(user: user, display_name: "Raw", status: "ok", picture: nil, picture_sha256: avatar.sha256, picture_bytes: avatar.byte_size,
                         picture_storage_key: avatar.key, picture_storage_content_type: "image/webp")
    other = r2_boss_image # not a person's: never enqueued for a user

    assert_equal 3, ImageStore::Deletions.count_for_users([ user.id ])
    assert_equal 0, R2Deletion.count
    assert_equal 3, ImageStore::Deletions.enqueue_for_users([ user.id ])
    assert_equal [ first.storage_key, second.storage_key, avatar.key ].sort, R2Deletion.pending.pluck(:object_key).sort
    assert_not_includes R2Deletion.pluck(:object_key), other.storage_key
    assert_equal 0, ImageStore::Deletions.enqueue_for_users([ user.id ]), "idempotent"
    assert_equal 0, ImageStore::Deletions.enqueue_for_users([])
    assert_equal 0, ImageStore::Deletions.count_for_users([ users(:new_user).id ])
  end
end
