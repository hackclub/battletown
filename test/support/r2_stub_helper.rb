require_relative "fake_r2"
require_relative "ship_images_helper"

# Everything the image-storage tests share: a loopback stand-in for R2 (never the real one), the R2_* settings pointing at it with known fake
# values (so a test can look for them in logs), a fresh ImageStore, and the check after every test that the client never used anything R2 rejects.
#
#   include R2StubHelper
#   test "..." do
#     r2_flag_on { ImageStore.put(kind: :ship, bytes: r2_webp) }
#     assert_equal 1, @r2.keys.size
#   end
module R2StubHelper
  extend ActiveSupport::Concern

  BUCKET = "test-bucket".freeze
  KEY_ID = "TESTKEYID0123456789".freeze
  SECRET = "testsecret/with+chars".freeze

  included do
    include ShipImagesHelper
    include ActiveJob::TestHelper # a queued drain is recorded, never run on a thread after the test

    setup do
      @r2 = FakeR2.new(bucket: BUCKET, key_id: KEY_ID)
      ENV["R2_BUCKET"] = BUCKET
      ENV["R2_ACCESS_KEY_ID"] = KEY_ID
      ENV["R2_SECRET_ACCESS_KEY"] = SECRET
      ENV["R2_ENDPOINT"] = @r2.url
      ImageStore.reset!
    end

    teardown do
      violations = @r2.violations
      @r2.stop
      ImageStore.reset!
      assert_empty violations, "the client may only PUT, GET, HEAD, DELETE and list, without the checksum features R2 rejects"
    end
  end

  # The block runs with the flag on (for everyone).
  def r2_flag_on(&block) = with_feature(:r2_storage, &block)

  # Short timeouts for the failure tests.
  def r2_fast_timeouts(connect: 1, read: 0.4)
    ImageStore::Config.override(connect_timeout: connect, read_timeout: read)
  end

  # A small valid WebP; each seed is a different picture (a different hash).
  def r2_webp(seed = 1) = webp_bytes(8 + seed, 6, [ (seed * 37) % 256, (seed * 91) % 256, (seed * 17) % 256 ])

  # Puts a picture straight into the stub the way the app would have, and returns its Stored (no flag involved).
  def r2_put_picture(kind = :ship, seed = 1) = ImageStore.put(kind: kind, bytes: r2_webp(seed))

  # Everything the log got inside the block, as a String.
  def r2_capture_log
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    logger.formatter = proc { |severity, _time, _program, message| "#{severity} #{message}\n" }
    was = Rails.logger
    Rails.logger = logger
    yield
    io.string
  ensure
    Rails.logger = was
  end
end
