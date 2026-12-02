require "test_helper"

# Real threads on real connections, so this commits (no wrapping transaction) and cleans up after itself.
class BossSettingConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  THREADS = 6

  setup { BossSetting.delete_all }
  teardown { BossSetting.delete_all }

  test "several callers on an empty table all get the one row and nothing raises" do
    gate = Queue.new
    threads = Array.new(THREADS) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          gate.pop
          BossSetting.current.id
        end
      end
    end
    THREADS.times { gate << :go }

    assert_equal [ 1 ] * THREADS, threads.map(&:value)
    assert_equal 1, BossSetting.count
  end
end
