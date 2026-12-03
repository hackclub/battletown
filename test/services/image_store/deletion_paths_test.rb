require "test_helper"
require_relative "../../support/r2_rows_helper"

# Every way a screenshot row can disappear must queue its object for deletion, because a cascade deletes the row and never the object. These are the
# paths that reach the database's ON DELETE CASCADE through the models rather than through the privacy API.
class ImageStoreDeletionPathsTest < ActiveSupport::TestCase
  include R2RowsHelper

  setup { r2_fast_timeouts }

  test "a player deleting a project queues the objects of its ships' screenshots (the ship rows and their images cascade away)" do
    row = r2_row(ImageStore::Slots::SHIP, 3)
    ship = Ship.find(ShipImage.where(id: row.id).pick(:ship_id))
    R2Deletion.delete_all

    assert_enqueued_with(job: ImageStore::DrainJob) { ship.project.discard! }

    assert_not ShipImage.exists?(row.id), "the row went with the project"
    assert_equal [ row.key ], R2Deletion.pending.pluck(:object_key)
    perform_enqueued_jobs only: ImageStore::DrainJob
    assert_empty @r2.keys, "and the drain removed the object"
  end

  test "destroying a ship directly queues its screenshots' objects too" do
    row = r2_row(ImageStore::Slots::SHIP, 4)
    ship = Ship.find(ShipImage.where(id: row.id).pick(:ship_id))
    R2Deletion.delete_all

    ship.destroy!

    assert_equal [ row.key ], R2Deletion.pending.pluck(:object_key)
  end

  test "a ship with Postgres-only screenshots queues nothing" do
    row = pg_row(ImageStore::Slots::SHIP, 5)
    Ship.find(ShipImage.where(id: row.id).pick(:ship_id)).destroy!

    assert_equal 0, R2Deletion.count
  end

  test "a destroy that rolls back takes the queued keys back with it" do
    row = r2_row(ImageStore::Slots::SHIP, 6)
    ship = Ship.find(ShipImage.where(id: row.id).pick(:ship_id))
    R2Deletion.delete_all

    ActiveRecord::Base.transaction do
      ship.destroy!
      raise ActiveRecord::Rollback
    end

    assert ShipImage.exists?(row.id)
    assert_equal 0, R2Deletion.count
  end
end
