require "test_helper"

class ImageStoreBreakerTest < ActiveSupport::TestCase
  include R2StubHelper

  setup do
    @now = 1000.0
    @breaker = ImageStore::Breaker.new(clock: -> { @now })
    @calls = 0
  end

  def failing(code = :timeout) = @breaker.call { @calls += 1; raise ImageStore::Unavailable, code }
  def working = @breaker.call { @calls += 1; :fine }

  test "five failures within thirty seconds open it, and then it fails fast without calling the block" do
    4.times { assert_raises(ImageStore::Unavailable) { failing } }
    assert_equal "closed", @breaker.state
    assert_raises(ImageStore::Unavailable) { failing }
    assert_equal "open", @breaker.state

    error = assert_raises(ImageStore::Unavailable) { working }
    assert_equal :breaker_open, error.code
    assert_equal 5, @calls
  end

  test "failures older than the window are forgotten" do
    4.times { assert_raises(ImageStore::Unavailable) { failing } }
    @now += 31
    assert_raises(ImageStore::Unavailable) { failing }
    assert_equal "closed", @breaker.state
  end

  test "after the cool-down one probe goes through; success closes it, failure reopens it" do
    5.times { assert_raises(ImageStore::Unavailable) { failing } }
    @now += 21
    assert_equal "half_open", @breaker.state

    assert_raises(ImageStore::Unavailable) { failing(:server) }
    assert_equal "open", @breaker.state, "a failed probe reopens it for a fresh cool-down"
    assert_equal :breaker_open, assert_raises(ImageStore::Unavailable) { working }.code

    @now += 21
    assert_equal :fine, working
    assert_equal "closed", @breaker.state
    assert_equal :fine, working
  end

  test "while the probe is running everyone else fails fast" do
    5.times { assert_raises(ImageStore::Unavailable) { failing } }
    @now += 21
    seen = nil
    @breaker.call { seen = assert_raises(ImageStore::Unavailable) { @breaker.call { :never } }.code }
    assert_equal :breaker_open, seen
  end

  test "a missing object or a wrong size is a problem with one picture, not an outage: it never opens the breaker" do
    10.times { assert_raises(ImageStore::Unavailable) { failing(:missing_object) } }
    10.times { assert_raises(ImageStore::Unavailable) { failing(:size_mismatch) } }
    assert_equal "closed", @breaker.state
    assert_equal :fine, working
  end

  test "a success clears the failures, and other errors pass through untouched" do
    4.times { assert_raises(ImageStore::Unavailable) { failing } }
    working
    4.times { assert_raises(ImageStore::Unavailable) { failing } }
    assert_equal "closed", @breaker.state
    assert_raises(ArgumentError) { @breaker.call { raise ArgumentError } }
  end

  test "through the client: it opens after five failed requests and then the stub sees none" do
    stored = ImageStore.put(kind: :ship, bytes: r2_webp)
    r2_fast_timeouts
    @r2.fail_all(:get, status: 500)
    5.times { assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key) } }
    seen = @r2.requests_for(:get).size

    assert_equal :breaker_open, assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key) }.code
    assert_equal seen, @r2.requests_for(:get).size

    # The injected clock lets the cool-down pass without waiting.
    clock = 0.0
    ImageStore.breaker = ImageStore::Breaker.new(clock: -> { clock })
    @r2.clear_failures
    assert_equal r2_webp, ImageStore.get(stored.key)
  end

  test "it is per process: a new breaker starts closed" do
    5.times { assert_raises(ImageStore::Unavailable) { failing } }
    assert_equal "closed", ImageStore::Breaker.new.state
  end
end
