require "test_helper"

class PostgresCounterStoreTest < ActiveSupport::TestCase
  setup { @store = PostgresCounterStore.new }

  def statements_during
    statements = []
    callback = ->(*, payload) { statements << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    statements
  end

  test "counts up from one and is shared by every store object (every process)" do
    assert_equal 1, @store.increment("rack::attack:1:req/ip:203.0.113.9", 1, expires_in: 60)
    assert_equal 2, @store.increment("rack::attack:1:req/ip:203.0.113.9", 1, expires_in: 60)
    assert_equal 3, PostgresCounterStore.new.increment("rack::attack:1:req/ip:203.0.113.9", 1, expires_in: 60)
    assert_equal 3, @store.read("rack::attack:1:req/ip:203.0.113.9")
    assert_equal 1, @store.increment("rack::attack:1:req/ip:203.0.113.10", 1, expires_in: 60), "another key has its own count"
  end

  test "a count is one statement, with the key as a bind value rather than in the SQL text" do
    statements = statements_during { @store.increment("rack::attack:1:req/ip:203.0.113.9", 1, expires_in: 60) }
    assert_equal 1, statements.size, statements.inspect
    assert_no_match(/203\.0\.113\.9/, statements.first)
    assert_no_match(/\b(BEGIN|FOR UPDATE)\b/, statements.first)
  end

  test "a count whose window has ended starts again, and the purge removes finished rows" do
    @store.increment("k", 1, expires_in: 60)
    @store.increment("k", 1, expires_in: 60)
    ActiveRecord::Base.connection.exec_update("UPDATE throttle_counters SET expires_at = statement_timestamp() - interval '2 minutes'")
    assert_nil @store.read("k")
    assert_equal 1, @store.increment("k", 1, expires_in: 60)

    ActiveRecord::Base.connection.exec_update("UPDATE throttle_counters SET expires_at = statement_timestamp() - interval '2 minutes'")
    always = PostgresCounterStore.new(random: Struct.new(:value) { def rand(_) = 0 }.new)
    always.increment("other", 1, expires_in: 60)
    assert_equal [ "other" ], ActiveRecord::Base.connection.select_values("SELECT key FROM throttle_counters")
  end

  test "write, read, delete and clear behave like a cache store's" do
    assert @store.write("k", 5, expires_in: 60)
    assert_equal 5, @store.read("k")
    assert_equal 6, @store.increment("k", 1, expires_in: 60)
    assert @store.delete("k")
    assert_nil @store.read("k")
    assert_not @store.delete("k")
    @store.increment("a", 1, expires_in: 60)
    @store.clear
    assert_nil @store.read("a")
  end

  test "Rack::Attack counts through it behind the fail-open wrapper" do
    cache = Rack::Attack::Cache.new(store: FailOpenCacheStore.new(@store))
    assert_equal 1, cache.count("req/ip:203.0.113.9", 60)
    assert_equal 2, cache.count("req/ip:203.0.113.9", 60)
  end
end
