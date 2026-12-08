require "test_helper"

class AdminCacheTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    @calls = 0
    travel_to Time.utc(2026, 11, 12, 15)
  end

  teardown do
    Rails.cache = @original
  end

  # AdminOverview.people stands in for the real queries and counts how often it is asked.
  def counting(&block) = stub_method(AdminOverview, :people, ->(today:) { @calls += 1 }, &block)

  test "a cold fetch works the numbers out once and a fresh one is read back" do
    counting do
      first = AdminCache.fetch(:overview_people, today: "2026-11-12")
      second = AdminCache.fetch(:overview_people, today: "2026-11-12")
      assert_equal 1, @calls
      assert_equal first.computed_at, second.computed_at
    end
  end

  test "a stale entry is served at once and one refresh is queued, however many ask" do
    counting do
      AdminCache.fetch(:overview_people, today: "2026-11-12")
      travel_to Time.utc(2026, 11, 12, 15, 10)
      assert_enqueued_jobs 1, only: AdminCacheRefreshJob do
        3.times { assert_equal 1, AdminCache.fetch(:overview_people, today: "2026-11-12").value }
      end
      assert_equal 1, @calls
    end
  end

  test "the refresh job replaces the entry, so the next read is fresh" do
    counting do
      AdminCache.fetch(:overview_people, today: "2026-11-12")
      travel_to Time.utc(2026, 11, 12, 15, 10)
      perform_enqueued_jobs { AdminCache.fetch(:overview_people, today: "2026-11-12") }
      assert_equal 2, @calls
      assert AdminCache.fetch(:overview_people, today: "2026-11-12").fresh?
      assert_equal 2, @calls
    end
  end

  test "an entry older than the keep time is worked out again by the caller" do
    counting do
      AdminCache.fetch(:overview_people, today: "2026-11-12")
      travel_to Time.utc(2026, 11, 12, 17)
      AdminCache.fetch(:overview_people, today: "2026-11-12")
      assert_equal 2, @calls
    end
  end
end
