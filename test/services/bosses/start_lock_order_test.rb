require "test_helper"
require_relative "../../support/bosses_helper"

# The admin's "Start the chain" against the same staff member's own ship submit. The documented lock order is user -> project -> ship -> chain
# (Bosses::Chain). Start writes an audit row whose actor_id is a foreign key to users, which needs a lock on that person's user row; if Start
# took the chain lock first, it would wait for the user row (held by the submit) while the submit waits for the chain: a deadlock.
class Bosses::StartLockOrderTest < ActiveSupport::TestCase
  include BossesHelper

  self.use_transactional_tests = false

  setup { Boss.delete_all }

  teardown do
    ActiveRecord::Base.connection_pool.enable_query_cache!
    AdminAuditEvent.where(action: "boss_started").delete_all
    Boss.delete_all
  end

  test "Start locks the staff member's user row before the chain, so it cannot deadlock with that person's own submit (user lock, then chain lock)" do
    ActiveRecord::Base.connection_pool.disable_query_cache!
    staff = users(:onboarded)
    user_held = Queue.new

    submit = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Ship.transaction do
          User.lock.find(staff.id) # Ships::Submit's first lock
          user_held << true
          sleep 0.5 # Start is now running and has to wait here, not on the chain
          Bosses::Chain.lock! # Bosses::Assign.attach
        end
        :ok
      rescue StandardError => error
        error
      end
    end

    start = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Timeout.timeout(10) { user_held.pop }
        Bosses::Start.call(actor: staff)
      rescue StandardError => error
        error
      end
    end

    results = [ submit.value, start.value ]
    assert_empty results.grep(Exception), "Start and the same person's submit must both finish: #{results.map { |r| r.is_a?(Exception) ? r.class : r.class }.inspect}"
    assert_equal 1, Boss.live.count, "Start still started the chain once the submit was done"
    assert_equal 1, AdminAuditEvent.where(action: "boss_started").count
  end

  test "Start starts the chain once, audits it, and does nothing when a boss is live" do
    staff = users(:onboarded)
    started = Bosses::Start.call(actor: staff)
    assert_equal [ 1, started ], [ Boss.count, Boss.live.first ]
    assert_equal 1, AdminAuditEvent.where(action: "boss_started", actor_id: staff.id).count

    assert_nil Bosses::Start.call(actor: staff)
    assert_equal [ 1, 1 ], [ Boss.count, AdminAuditEvent.where(action: "boss_started").count ]
  end
end
