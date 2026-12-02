require "test_helper"

# Real threads on real connections, so this commits (no wrapping transaction) and cleans up after itself.
class BossSettingConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  # The test pool is 5 and this thread may hold one of them, so the threads must be fewer than the 4 that are left: each holds its connection
  # until the gate opens, and a thread that has to wait for one could wait for a connection that is never given back.
  THREADS = 3

  setup { BossSetting.delete_all }
  teardown { BossSetting.delete_all }

  test "several callers on an empty table all get the one row and nothing raises" do
    pool = ActiveRecord::Base.connection_pool
    assert_operator THREADS, :<, pool.size - 1, "more threads than free connections would wait for a connection"
    held_before = pool.connections.count(&:in_use?)

    gate = Queue.new
    threads = Array.new(THREADS) do
      Thread.new do
        pool.with_connection do
          gate.pop
          BossSetting.current.id
        end
      ensure
        # `BossSetting.current` runs its INSERT on `connection`, which leases it to the thread for good; a thread of ours is not a request,
        # so nothing else would give it back (a pool only takes connections back from dead threads when it runs out).
        pool.release_connection
      end
    end
    THREADS.times { gate << :go }

    assert_equal [ 1 ] * THREADS, threads.map(&:value)
    assert_equal 1, BossSetting.count
    assert_equal held_before, pool.connections.count(&:in_use?), "every thread gave its connection back"
  end
end
