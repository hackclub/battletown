require "test_helper"
require_relative "../../support/r2_stub_helper"

# The deletion outbox must never lose or block a deletion.
class ImageStoreOutboxDrainTest < ActiveSupport::TestCase
  include R2StubHelper

  setup { r2_fast_timeouts }

  # The back-off is LEAST(POWER(2, attempts), 60) minutes, and POWER(2, n) overflows a double at n = 1024: Postgres raises for the WHOLE query, so one
  # key that failed for weeks (revoked credentials, a bucket policy) would stop every other pending deletion, including the objects of people erased
  # through the privacy API. The exponent is capped.
  test "a pending deletion with a thousand attempts does not stop the drain from deleting everything else" do
    stuck = r2_put_picture(:ship, 1)
    fine = r2_put_picture(:ship, 2)
    ImageStore::Deletions.enqueue([ stuck.key, fine.key ])
    R2Deletion.where(object_key: stuck.key).update_all(attempts: 1100, last_attempt_at: 3.days.ago, last_error_code: "forbidden")

    result = nil
    assert_nothing_raised { result = ImageStore::Deletions.drain }

    assert_not_includes @r2.keys, fine.key, "the healthy deletion was done"
    assert_operator result.done, :>=, 1
  end

  test "a deferred enqueue (a put nobody saw finish) is not drained until the first back-off has passed, then it is" do
    stored = r2_put_picture(:ship, 3)
    ImageStore::Deletions.enqueue([ stored.key ], defer: true)

    assert_equal 0, ImageStore::Deletions.drain.done
    assert_includes @r2.keys, stored.key, "the object waits out the pause, so a delete cannot overtake a store still landing"

    assert_equal 1, ImageStore::Deletions.drain(now: 2.minutes.from_now).done
    assert_not_includes @r2.keys, stored.key
  end

  test "the back-off stays at its cap for any attempts count, so a stuck row is retried hourly" do
    stuck = r2_put_picture(:ship, 4)
    ImageStore::Deletions.enqueue([ stuck.key ])
    R2Deletion.where(object_key: stuck.key).update_all(attempts: 2_000_000_000, last_attempt_at: 59.minutes.ago)

    assert_equal 0, ImageStore::Deletions.drain.done + ImageStore::Deletions.drain.failed
    assert_equal 1, ImageStore::Deletions.drain(now: 61.minutes.from_now).done
  end
end
