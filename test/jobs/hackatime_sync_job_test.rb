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

  test "syncs the player's last days through Hours::Sync when live hours are on" do
    user = users(:onboarded)
    today = Hours::Days.today(user.time_zone)
    calls = nil
    stub_method(Hackatime, :source_name, -> { "http" }) do
      calls = stub_method(Hours::Sync, :call, ->(*, **) { Hours::Sync::Summary.empty }) { HackatimeSyncJob.perform_now(user.id) }
    end
    assert_equal 1, calls.size, "the job failed before reaching Hours::Sync"
    args, kwargs = calls.first
    assert_equal [ user ], args
    assert_equal today - (Hackatime::SyncNow::DAYS - 1), kwargs[:from]
    assert_equal today, kwargs[:to]
    assert_kind_of Hackatime::HttpSource, kwargs[:source]
  end

  test "after the sync the job runs the automatic project switch, and a failure there is only logged" do
    user = users(:onboarded)
    switched = []
    stub_method(Hackatime, :source_name, -> { "http" }) do
      stub_method(Hours::Sync, :call, ->(*, **) { Hours::Sync::Summary.empty }) do
        stub_method(Projects::AutoSwitch, :safely, ->(who, **kwargs) { switched << [ who, kwargs[:since] ] }) { HackatimeSyncJob.perform_now(user.id) }
      end
    end
    assert_equal [ user ], switched.map(&:first)
    assert_kind_of Time, switched.first.last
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

  test "after the hours are credited the engine DMs run for that player, and never before" do
    user = users(:onboarded)
    order = []
    stub_method(Hackatime, :source_name, -> { "http" }) do
      stub_method(Hours::Sync, :call, ->(*, **) { order << :sync; Hours::Sync::Summary.empty }) do
        stub_method(Dms::AfterSync, :call, ->(*, **) { order << :after_sync }) { HackatimeSyncJob.perform_now(user.id) }
      end
    end
    assert_equal %i[sync after_sync], order
  end

  test "a failed sync does not run the engine DMs" do
    user = users(:onboarded)
    ran = false
    stub_method(Hackatime, :source_name, -> { "http" }) do
      stub_method(Hours::Sync, :call, ->(*, **) { raise Hackatime::Client::RetryableError.new("rate_limited") }) do
        stub_method(Dms::AfterSync, :call, ->(*, **) { ran = true }) { HackatimeSyncJob.perform_now(user.id) }
      end
    end
    assert_not ran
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

  test "later passes the request time and kind to the job only when a dashboard gives them" do
    user = users(:onboarded)
    HackatimeConnection.create!(user: user, hackatime_uid: "77", access_token: "t", scopes: "profile read", connected_at: Time.current)
    at = Time.current
    stub_method(Hackatime, :source_name, -> { "http" }) do
      assert_enqueued_with(job: HackatimeSyncJob, args: [ user.id, at.to_f, "page" ]) { Hackatime::SyncNow.later(user, requested_at: at) }
      Rails.cache.clear
      assert_enqueued_with(job: HackatimeSyncJob, args: [ user.id ]) { Hackatime::SyncNow.later(user) }
    end
  end

  test "a dashboard's sync logs one freshness line with the delay, the outcome and whether hours changed" do
    credited = Hours::Sync::Summary.empty.with(credited_seconds: 60)
    assert_match(/\Ahackatime_freshness via=page elapsed=\d+\.\d{3} outcome=success changed=true\z/, freshness_lines(->(*, **) { credited }).sole)
    assert_match(/outcome=success changed=false\z/, freshness_lines(->(*, **) { Hours::Sync::Summary.empty }).sole)
    assert_match(/outcome=skipped changed=unknown error=RetryableError code=rate_limited\z/,
                 freshness_lines(->(*, **) { raise Hackatime::Client::RetryableError.new("rate_limited") }).sole)
    assert_match(/outcome=failed changed=unknown error=KeyError\z/, freshness_lines(->(*, **) { raise KeyError }).sole)
  end

  test "a failure after the hours were credited adds no second line, and a job without a request time logs none" do
    empty = ->(*, **) { Hours::Sync::Summary.empty }
    stub_method(Dms::AfterSync, :call, ->(*, **) { raise KeyError }) do
      assert_equal 1, freshness_lines(empty).size
    end
    assert_empty freshness_lines(empty, args: [])
  end

  private

  def freshness_lines(sync, args: [ Time.current.to_f, "page" ])
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    stub_method(Hackatime, :source_name, -> { "http" }) do
      stub_method(Hours::Sync, :call, sync) { HackatimeSyncJob.perform_now(users(:onboarded).id, *args) }
    end
    io.string.lines(chomp: true).grep(/\Ahackatime_freshness/)
  ensure
    Rails.logger = original
  end
end
