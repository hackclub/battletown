require "test_helper"
require_relative "../../support/ysws_import_helper"

# The Airtable source's circuit breaker and single flight: a failed fetch is remembered, so an outage costs one failed sync a minute at most.
class YswsImportSourceBreakerTest < ActiveSupport::TestCase
  include YswsImportHelper

  Unavailable = YswsImport::Source::Airtable::Unavailable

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

  setup { YswsImport::Source::Airtable.reset_breaker! }
  teardown { YswsImport::Source::Airtable.reset_breaker! }

  def source(client) = YswsImport::Source::Airtable.new(client: client)

  test "a failed fetch opens the breaker: the next calls raise at once with no network call" do
    client = CountingClient.new(error: Airtable::Error::ConnectionFailed.new)
    airtable = source(client)
    assert_raises(Unavailable) { airtable.all_ships }
    assert_equal 1, client.calls
    3.times { assert_raises(Unavailable) { airtable.all_ships } }
    assert_equal 1, client.calls
  end

  test "the breaker is shared by every source instance and closes after a minute" do
    client = CountingClient.new(error: Airtable::Error::ServerError.new(status: 503))
    assert_raises(Unavailable) { source(client).all_ships }
    assert_raises(Unavailable) { source(client).all_ships }
    assert_equal 1, client.calls
    travel 61.seconds do
      assert_raises(Unavailable) { source(client).all_ships }
      assert_equal 2, client.calls
    end
  end

  test "a 429 with a longer Retry-After keeps the breaker open that long" do
    client = CountingClient.new(error: Airtable::Error::RateLimited.new(300))
    assert_raises(Unavailable) { source(client).all_ships }
    travel 120.seconds do
      assert_raises(Unavailable) { source(client).all_ships }
      assert_equal 1, client.calls
    end
    travel 301.seconds do
      assert_raises(Unavailable) { source(client).all_ships }
      assert_equal 2, client.calls
    end
  end

  test "a short Retry-After still waits the minimum" do
    client = CountingClient.new(error: Airtable::Error::RateLimited.new(2))
    assert_raises(Unavailable) { source(client).all_ships }
    travel 30.seconds do
      assert_raises(Unavailable) { source(client).all_ships }
      assert_equal 1, client.calls
    end
  end

  test "a fetch over the deadline counts as a failure" do
    client = CountingClient.new(delay: 2)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(Unavailable) { source(client).all_ships(deadline: 0.2.seconds) }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1.5
    assert YswsImport::Source::Airtable.breaker_open?
  end

  test "a success returns the rows with an email and does not open the breaker" do
    client = CountingClient.new(rows: [ { "id" => "rec1", "fields" => { "Email" => " A@Example.com ", "Code URL" => "https://github.com/a/b" } },
                                        { "id" => "rec2", "fields" => {} } ])
    pairs = source(client).all_ships
    assert_equal [ "a@example.com" ], pairs.map(&:first)
    assert_equal "rec1", pairs.first.last.record_id
    assert_not YswsImport::Source::Airtable.breaker_open?
  end

  test "the trimmed email is read from the field's real name, which the table config asks for" do
    client = CountingClient.new(rows: [ { "id" => "rec1", "fields" => { "Email - Trimmed & Lowercased" => "t@example.com", "Email" => "Other@Example.com" } } ])
    assert_equal [ "t@example.com" ], source(client).all_ships.map(&:first)
    assert_includes Airtable::Config.projects.email_fields, "Email - Trimmed & Lowercased"
  end

  test "a second fetch while one runs is skipped, not queued" do
    client = CountingClient.new(rows: [], delay: 0.3)
    airtable = source(client)
    first = Thread.new { airtable.all_ships }
    sleep 0.1
    assert_raises(YswsImport::Source::Airtable::Busy) { airtable.all_ships }
    first.join
    assert_equal 1, client.calls
    assert_not YswsImport::Source::Airtable.breaker_open?
  end
end
