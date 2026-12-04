require "test_helper"
require_relative "../../support/ysws_import_helper"

# The Airtable source's circuit breaker: a failed lookup is remembered, so an outage never slows every sign-in.
class YswsImportSourceBreakerTest < ActiveSupport::TestCase
  include YswsImportHelper

  class CountingClient
    attr_reader :calls

    def initialize(error: nil, rows: [], delay: nil)
      @error, @rows, @delay, @calls = error, rows, delay, 0
    end

    def list_program_rows(program:)
      @calls += 1
      sleep @delay if @delay
      raise @error if @error

      @rows
    end
  end

  setup do
    YswsImport::Source::Airtable.reset_breaker!
    @user = users(:new_user)
    @old = users(:onboarded)
  end

  teardown { YswsImport::Source::Airtable.reset_breaker! }

  def source(client) = YswsImport::Source::Airtable.new(client: client)

  test "a failed fetch opens the breaker: the next lookups raise at once with no network call" do
    client = CountingClient.new(error: Airtable::Error::ConnectionFailed.new)
    airtable = source(client)
    assert_raises(YswsImport::Source::Airtable::Unavailable) { airtable.ships_for("a@example.com") }
    assert_equal 1, client.calls
    3.times { assert_raises(YswsImport::Source::Airtable::Unavailable) { airtable.ships_for("a@example.com") } }
    assert_equal 1, client.calls
  end

  test "the breaker is shared by every source instance and closes after a minute" do
    client = CountingClient.new(error: Airtable::Error::ServerError.new(status: 503))
    assert_raises(YswsImport::Source::Airtable::Unavailable) { source(client).ships_for("a@example.com") }
    assert_raises(YswsImport::Source::Airtable::Unavailable) { source(client).ships_for("a@example.com") }
    assert_equal 1, client.calls
    travel 61.seconds do
      assert_raises(YswsImport::Source::Airtable::Unavailable) { source(client).ships_for("a@example.com") }
      assert_equal 2, client.calls
    end
  end

  test "a 429 with a longer Retry-After keeps the breaker open that long" do
    client = CountingClient.new(error: Airtable::Error::RateLimited.new(300))
    assert_raises(YswsImport::Source::Airtable::Unavailable) { source(client).ships_for("a@example.com") }
    travel 120.seconds do
      assert_raises(YswsImport::Source::Airtable::Unavailable) { source(client).ships_for("a@example.com") }
      assert_equal 1, client.calls
    end
    travel 301.seconds do
      assert_raises(YswsImport::Source::Airtable::Unavailable) { source(client).ships_for("a@example.com") }
      assert_equal 2, client.calls
    end
  end

  test "a short Retry-After still waits the minimum" do
    client = CountingClient.new(error: Airtable::Error::RateLimited.new(2))
    assert_raises(YswsImport::Source::Airtable::Unavailable) { source(client).ships_for("a@example.com") }
    travel 30.seconds do
      assert_raises(YswsImport::Source::Airtable::Unavailable) { source(client).ships_for("a@example.com") }
      assert_equal 1, client.calls
    end
  end

  test "a lookup over the deadline counts as a failure" do
    stub_const_deadline(0.2.seconds) do
      client = CountingClient.new(delay: 2)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_raises(YswsImport::Source::Airtable::Unavailable) { source(client).ships_for("a@example.com") }
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1.5
      assert YswsImport::Source::Airtable.breaker_open?
    end
  end

  test "a success does not open the breaker, and an empty answer is an answer" do
    client = CountingClient.new(rows: [ { "id" => "rec1", "fields" => { "Email" => "a@example.com" } } ])
    assert_equal [], source(client).ships_for("nobody@example.com")
    assert_not YswsImport::Source::Airtable.breaker_open?
  end

  test "sign-in matching is fast and unharmed when Airtable errors, for a new player" do
    client = CountingClient.new(error: Airtable::Error::Timeout.new)
    airtable = source(client)
    assert_not YswsImport::Matcher.call(@user, source: airtable)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_not YswsImport::Matcher.call(@user, source: airtable)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.5
    assert_equal 1, client.calls
    assert_nil YswsImport::Choice.for(@user)
  end

  test "a failed lookup never stamps an existing player, and recovery stamps them" do
    client = CountingClient.new(error: Airtable::Error::ServerError.new(status: 500))
    airtable = source(client)
    2.times { assert_not YswsImport::Matcher.call(@old, source: airtable) }
    assert_nil @old.reload.ysws_import_checked_at
    assert_equal 1, client.calls

    YswsImport::Source::Airtable.reset_breaker!
    ok = source(CountingClient.new(rows: []))
    YswsImport::Matcher.call(@old, source: ok)
    assert_not_nil @old.reload.ysws_import_checked_at
  end

  test "a real cache store can hold the index (a fetched table is cached, found by email, and not fetched again)" do
    ProcessCache.use(ActiveSupport::Cache::MemoryStore.new) do
      client = CountingClient.new(rows: [ { "id" => "rec1", "fields" => { "Email" => "a@example.com", "Code URL" => "https://github.com/a/b" } } ])
      airtable = source(client)
      assert_equal 1, airtable.ships_for("A@example.com").size
      assert_equal [], airtable.ships_for("b@example.com")
      assert_equal 1, client.calls
    end
  end

  test "concurrent cold-cache lookups fetch once" do
    ProcessCache.use(ActiveSupport::Cache::MemoryStore.new) do
      client = CountingClient.new(rows: [], delay: 0.2)
      airtable = source(client)
      4.times.map { Thread.new { airtable.ships_for("a@example.com") } }.each(&:join)
      assert_equal 1, client.calls
    end
  end

  test "concurrent lookups during a failure make one call" do
    client = CountingClient.new(error: Airtable::Error::Timeout.new, delay: 0.2)
    airtable = source(client)
    4.times.map { Thread.new { airtable.ships_for("a@example.com") rescue nil } }.each(&:join)
    assert_equal 1, client.calls
  end

  private

  def stub_const_deadline(value)
    klass = YswsImport::Source::Airtable
    old = klass::DEADLINE
    klass.send(:remove_const, :DEADLINE)
    klass.const_set(:DEADLINE, value)
    yield
  ensure
    klass.send(:remove_const, :DEADLINE)
    klass.const_set(:DEADLINE, old)
  end
end
