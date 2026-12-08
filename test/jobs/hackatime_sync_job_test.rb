require "test_helper"

class HackatimeSyncJobTest < ActiveJob::TestCase
  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
  end

  teardown { Rails.cache = @original_cache }

  test "a missing player is ignored and a failure never raises" do
    assert_nothing_raised { HackatimeSyncJob.perform_now(0) }
  end

  test "later does nothing while the hours source is not http" do
    user = User.new(id: 1)
    assert_no_enqueued_jobs { Hackatime::SyncNow.later(user) }
  end

  test "later queues at most once a minute for a connected player" do
    user = users(:onboarded)
    HackatimeConnection.create!(user: user, hackatime_uid: "77", access_token: "t", scopes: "profile read", connected_at: Time.current)
    stub_method(Hackatime, :source_name, -> { "http" }) do
      assert_enqueued_jobs(1, only: HackatimeSyncJob) { 3.times { Hackatime::SyncNow.later(user) } }
    end
  end

  test "later skips a player who must reconnect or was synced a moment ago" do
    user = users(:onboarded)
    connection = HackatimeConnection.create!(user: user, hackatime_uid: "77", access_token: "t", scopes: "profile read", connected_at: Time.current,
                                             last_synced_at: 10.seconds.ago)
    stub_method(Hackatime, :source_name, -> { "http" }) do
      assert_no_enqueued_jobs { Hackatime::SyncNow.later(user.reload) }
      connection.update!(last_synced_at: 5.minutes.ago, needs_reconnect: true)
      assert_no_enqueued_jobs { Hackatime::SyncNow.later(user.reload) }
    end
  end
end
