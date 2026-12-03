require "test_helper"
require_relative "../../support/ships_test_support"

# ShipImages::Prune with R2-backed rows: the rows go as before and their objects are queued for deletion in the same transaction.
class ShipImages::PruneR2Test < ActiveSupport::TestCase
  include ShipsTestSupport
  include R2StubHelper

  setup do
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    Flipper.enable(:ship_screenshots)
  end

  teardown { Flipper.disable(:ship_screenshots) }

  def image_for(ship, position, kind)
    if kind == :r2
      stored = r2_put_picture(:ship, position)
      ShipImage.create!(ship: ship, user: @user, position: position, content: nil, storage_key: stored.key, storage_content_type: stored.content_type,
                        width: 9, height: 6, byte_size: stored.byte_size, sha256: stored.sha256)
    else
      bytes = r2_webp(position + 10)
      ShipImage.create!(ship: ship, user: @user, position: position, content: bytes, width: 9, height: 6, byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes))
    end
  end

  test "a long-withdrawn ship's screenshots are deleted, R2 and Postgres alike, and the R2 objects are queued" do
    ship = submit_ship(@project)
    r2_image = image_for(ship, 1, :r2)
    image_for(ship, 2, :postgres)
    assert Ships::Withdraw.call(ship: ship)
    Ship.where(id: ship.id).update_all(updated_at: 90.days.ago)

    result = ShipImages::Prune.call

    assert_equal 2, result.withdrawn
    assert_equal 0, ShipImage.count
    assert_equal [ r2_image.storage_key ], R2Deletion.pending.pluck(:object_key)
    ImageStore::Deletions.drain
    assert_empty @r2.keys
  end

  test "removing rows queues a drain for after the commit when an R2 object is waiting, and none for Postgres rows only" do
    ship = submit_ship(@project)
    image_for(ship, 1, :r2)
    image_for(ship, 2, :postgres)
    assert Ships::Withdraw.call(ship: ship)
    Ship.where(id: ship.id).update_all(updated_at: 90.days.ago)

    assert_enqueued_with(job: ImageStore::DrainJob) { ShipImages::Prune.call }

    again = submit_ship(@project, submit: false)
    image_for(again, 3, :postgres)
    assert_no_enqueued_jobs { assert_equal 1, ImageStore.delete_rows(ShipImage.where(ship_id: again.id)) }
  end

  test "a recently withdrawn ship keeps its screenshots and nothing is queued" do
    ship = submit_ship(@project)
    image_for(ship, 1, :r2)
    assert Ships::Withdraw.call(ship: ship)

    assert_equal 0, ShipImages::Prune.call.withdrawn
    assert_equal 1, ShipImage.count
    assert_empty R2Deletion.pending
  end

  test "with the flag off the prune does nothing, whatever the rows hold" do
    Flipper.disable(:ship_screenshots)
    ship = submit_ship(@project)
    image_for(ship, 1, :r2)

    assert_predicate ShipImages::Prune.call, :skipped
    assert_empty R2Deletion.pending
  end
end
