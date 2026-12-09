require "test_helper"

class ProcessCacheTest < ActiveSupport::TestCase
  # A test that swaps Rails.env to "development" around a request must not be able to turn the null store into a real one for the rest of the process.
  test "the store stays a null store in tests, even when Rails.env is swapped around a call" do
    original = Rails.env
    Rails.env = "development"
    ProcessCache.write("process_cache_test/key", true)
    assert_not ProcessCache.exist?("process_cache_test/key")
  ensure
    Rails.env = original
    assert_instance_of ActiveSupport::Cache::NullStore, ProcessCache.store
  end
end
