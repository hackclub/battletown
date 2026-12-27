require "test_helper"
require_relative "../../support/slack_profiles_helper"
require_relative "../../support/r2_rows_helper"

# Review (data loss and consistency): objects that end up in R2 with no row and no outbox entry, in paths the design says cannot lose an object.
# Each of these fails today. The sweeper (24 h grace, and a dry run until someone sets APPLY=1) is the only thing that would ever find them.
class ImageStoreOrphansReviewDatalossTest < ActiveSupport::TestCase
  include SlackProfilesHelper
  include R2RowsHelper

  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    r2_fast_timeouts
  end

  teardown { Rails.cache = @original_cache }

  def pending_keys = R2Deletion.pending.pluck(:object_key)

  def processed(seed)
    bytes = r2_webp(seed)
    ShipImages::Processed.new(content: bytes, width: 8, height: 6, byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes))
  end

  # Ship#before_destroy used to lock and read only the screenshots that HAD a key, so a row whose key a backfill set after that SELECT (the row was not
  # locked: the UPDATE did not wait) cascaded away with nothing in the outbox. Privacy::Deleter and ImageStore.delete_rows lock every row for exactly
  # this reason, and so does Ship now: the backfill's UPDATE then waits for the ship's transaction and finds the row gone (test/services/image_store/
  # backfill_concurrency_test.rb shows the waiting and the thrown-away object). A second connection cannot see this test's uncommitted rows, so
  # what is checked here is the lock itself: a FOR UPDATE over the ship's screenshots that does not skip the rows with no key yet.
  test "Ship#destroy locks every screenshot row, including the ones a backfill has not given a key yet" do
    row = pg_row(ImageStore::Slots::SHIP, 21)
    ship = Ship.find(ShipImage.where(id: row.id).pick(:ship_id))
    locks = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      locks << payload[:sql] if payload[:sql].match?(/FROM "ship_images".*FOR UPDATE/m)
    end

    ship.destroy!

    assert_not ShipImage.exists?(row.id), "the screenshot went with its ship"
    assert locks.any?, "the ship locked its screenshots"
    assert locks.none? { |sql| sql.include?("storage_key\" IS NOT NULL") }, "the lock must not skip rows that have no key yet"
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  # Same window for a Slack picture: SlackProfiles::Refresh loads the full row, downloads the picture (seconds), then saves. slack_profiles has no
  # lock_version, so when the backfill sets the key in between, the save writes key NULL over it (Rails sees nil -> nil, no change) and never
  # enqueues the object the backfill put.
  test "a backfill landing between a Slack refresh's load and its save leaves the backfilled object unqueued" do
    row = pg_row(ImageStore::Slots::AVATAR, 22)
    profile = SlackProfile.find(row.id) # Refresh#succeed: loaded with key nil

    assert_equal 1, ImageStore::Backfill.call("slack_profiles", ImageStore::Slots::AVATAR, apply: true).moved
    backfilled_key = SlackProfile.where(id: row.id).pick(:picture_storage_key)
    assert_includes @r2.keys, backfilled_key

    profile.attach_picture(processed(23)) # flag off: the new picture goes to Postgres
    profile.save!

    assert_nil SlackProfile.where(id: row.id).pick(:picture_storage_key), "the row serves the Postgres copy now"
    assert_includes pending_keys, backfilled_key, "the object the row stopped using must be queued for deletion"
  end

  # The comment on Backfill.set_key says the UPDATE touches no lock_version, "so an admin's open edit form is not invalidated by a move that changes
  # nothing they can see". Rails' update_all bumps lock_version on a model with optimistic locking (see the SQL), so every admin who had a shop item
  # or boss picture open when the backfill reached it gets "Someone else changed this" and loses their edit.
  test "the backfill does not invalidate an admin's open shop item edit form" do
    row = pg_row(ImageStore::Slots::SHOP, 24)
    open_form = ShopItem.find(row.id)

    ImageStore::Backfill.call("shop_items", ImageStore::Slots::SHOP, apply: true)

    assert_nothing_raised { open_form.update!(description: "edited while the backfill ran") }
  end
end
