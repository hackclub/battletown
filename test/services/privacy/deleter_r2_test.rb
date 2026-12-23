require "test_helper"
require_relative "../../support/every_table_rows"
require_relative "../../support/token_revocation_double"

# Privacy::Deleter with pictures in R2: a cascade deletes the rows but never their objects, so the deleter writes every key of the person's rows to the
# r2_deletions outbox in the same transaction, BEFORE the rows cascade away; a dry run reports the same number and writes nothing.
class PrivacyDeleterR2Test < ActiveSupport::TestCase
  include R2StubHelper
  include TokenRevocationDouble
  include EveryTableRows

  setup { r2_fast_timeouts }

  def subject_for(user) = Privacy::TokenVerifier::Subject.new(emails: [], slack_id: nil, identity_id: user.hca_uid)

  # The guard user's rows in R2 for real: the stub holds their objects, so a drain has something to delete.
  def person_with_objects
    user = user_with_rows_in_every_table
    stored = [ r2_put_picture(:ship, 1), r2_put_picture(:avatar, 2) ]
    ShipImage.where(user_id: user.id, position: 2).update_all(storage_key: stored[0].key)
    SlackProfile.where(user_id: user.id).update_all(picture_storage_key: stored[1].key)
    R2Deletion.delete_all # the guard user's own outbox row is not what these tests are about
    [ user, stored.map(&:key) ]
  end

  test "a real run queues every R2 key of the person's rows before the rows cascade away, in the same transaction" do
    user, keys = person_with_objects

    result = Privacy::Deleter.new(subject_for(user)).call(dry_run: false)

    assert_equal 2, result.stored_objects
    assert_equal keys.sort, R2Deletion.pending.pluck(:object_key).sort
    assert_not ShipImage.exists?(user_id: user.id)
    assert_not SlackProfile.exists?(user_id: user.id)
    assert_not result.deleted.key?("r2_deletions"), "the outbox is not about the person"
  end

  test "the dry run reports the same stored_objects, writes nothing and queues no drain" do
    user, keys = person_with_objects
    subject = subject_for(user)
    requests = @r2.request_count

    dry = Privacy::Deleter.new(subject).call(dry_run: true)

    assert_equal 2, dry.stored_objects
    assert_equal 0, R2Deletion.count, "rolled back with everything else"
    assert ShipImage.exists?(user_id: user.id)
    assert_no_enqueued_jobs only: ImageStore::DrainJob
    assert_equal requests, @r2.request_count, "a dry run never asks R2 for anything"

    real = Privacy::Deleter.new(subject).call(dry_run: false)
    assert_equal dry, real
    assert_equal keys.sort, R2Deletion.pending.pluck(:object_key).sort
  end

  test "the count follows the rows, not the outbox: a key that is already pending still counts, and is not written twice" do
    user, keys = person_with_objects
    ImageStore::Deletions.enqueue([ keys.first ])
    subject = subject_for(user)

    assert_equal 2, Privacy::Deleter.new(subject).call(dry_run: true).stored_objects
    assert_equal 2, Privacy::Deleter.new(subject).call(dry_run: false).stored_objects
    assert_equal keys.sort, R2Deletion.pending.pluck(:object_key).sort
  end

  test "the real run drains after the commit: the drain job is queued, and running it empties the bucket of the person's objects" do
    user, keys = person_with_objects
    other = r2_put_picture(:boss, 9) # somebody else's (a boss picture): must stay

    assert_enqueued_with(job: ImageStore::DrainJob) { Privacy::Deleter.new(subject_for(user)).call(dry_run: false) }
    perform_enqueued_jobs only: ImageStore::DrainJob

    assert_equal [ other.key ], @r2.keys
    assert_empty (keys & @r2.keys)
    assert_equal 0, R2Deletion.pending.where(object_key: keys).count
  end

  test "a person with no R2-backed rows queues nothing and no job" do
    user = users(:onboarded)
    Notification.create!(user: user, kind: "daily_reminder", status: "sent", scheduled_for: Time.current, due_at: Time.current, idempotency_key: "n-1")

    result = Privacy::Deleter.new(subject_for(user)).call(dry_run: false)

    assert_equal 0, result.stored_objects
    assert_equal 0, R2Deletion.count
    assert_no_enqueued_jobs only: ImageStore::DrainJob
  end

  test "a Postgres-only picture (bytes, no key) queues nothing" do
    user = user_with_rows_in_every_table
    ShipImage.where(user_id: user.id, position: 2).delete_all
    SlackProfile.where(user_id: user.id).update_all(picture: "RIFFguard".b, picture_storage_key: nil, picture_storage_content_type: nil)
    R2Deletion.delete_all

    assert_equal 0, Privacy::Deleter.new(subject_for(user)).call(dry_run: false).stored_objects
    assert_equal 0, R2Deletion.count
  end

  test "two people deleted together: every key of both" do
    first, first_keys = person_with_objects
    second = User.create!(hca_uid: "r2-second-#{SecureRandom.hex(4)}", display_name: "Second", email: "second-r2@example.test")
    first.update_columns(email: "first-r2@example.test")
    stored = r2_put_picture(:avatar, 7)
    SlackProfile.create!(user: second, display_name: "Two", status: "ok", picture_storage_key: stored.key, picture_storage_content_type: "image/webp", picture_bytes: stored.byte_size,
                         picture_sha256: stored.sha256)
    subject = Privacy::TokenVerifier::Subject.new(emails: [ first.email, second.email ], slack_id: nil, identity_id: nil)

    result = Privacy::Deleter.new(subject).call(dry_run: false)

    assert_equal 3, result.stored_objects
    assert_equal (first_keys + [ stored.key ]).sort, R2Deletion.pending.pluck(:object_key).sort
  end

  test "when R2 is down the rows are still deleted and the keys wait in the outbox until a drain succeeds" do
    user, keys = person_with_objects
    @r2.fail_all(:delete, status: 500)

    Privacy::Deleter.new(subject_for(user)).call(dry_run: false)
    now = Time.current
    assert_equal 2, ImageStore::Deletions.drain(now: now).failed
    assert_equal keys.sort, @r2.keys.sort
    assert_equal [ 1, 1 ], R2Deletion.pending.where(object_key: keys).pluck(:attempts)

    @r2.clear_failures
    assert_equal 2, ImageStore::Deletions.drain(now: now + 3.minutes).done
    assert_empty @r2.keys
  end

  # ship_images has no composite foreign key to (ship, owner), so a row whose user_id is not its ship's owner is possible in principle (the prune
  # task looks for exactly that). Deleting the ship's owner cascades it away through ship_id, so its object must be queued too.
  test "a screenshot row on the person's ship that names somebody else as its owner is queued as well" do
    user = user_with_rows_in_every_table
    bystander = User.create!(hca_uid: "r2-bystander-#{SecureRandom.hex(4)}", display_name: "Bystander")
    ship = Ship.where(user_id: user.id).first
    stored = r2_put_picture(:ship, 5)
    ShipImage.where(ship_id: ship.id).delete_all
    image = ShipImage.create!(ship: ship, user: user, position: 3, content: nil, storage_key: stored.key, storage_content_type: "image/webp", byte_size: stored.byte_size,
                              width: 8, height: 6, sha256: stored.sha256)
    image.update_columns(user_id: bystander.id) # the model refuses this (validation); only a bug or hand-written SQL could produce it
    R2Deletion.delete_all
    subject = subject_for(user)
    slack_key = SlackProfile.where(user_id: user.id).pick(:picture_storage_key) # the guard user's own picture, queued as before

    assert_equal 2, Privacy::Deleter.new(subject).call(dry_run: true).stored_objects
    assert_equal 2, Privacy::Deleter.new(subject).call(dry_run: false).stored_objects

    assert_not ShipImage.exists?(ship_id: ship.id), "the row cascaded away with the ship"
    assert_equal [ stored.key, slack_key ].sort, R2Deletion.pending.pluck(:object_key).sort, "and its object did not get left behind"
  end
end
