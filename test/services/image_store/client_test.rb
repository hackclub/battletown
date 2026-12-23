require "test_helper"

class ImageStoreClientTest < ActiveSupport::TestCase
  include R2StubHelper

  setup { r2_fast_timeouts }

  test "put, head, get and delete round trip, with the picture's sha256 in the object's own metadata" do
    bytes = r2_webp
    stored = ImageStore.put(kind: :ship, bytes: bytes)

    assert_equal bytes.bytesize, stored.byte_size
    assert_equal Digest::SHA256.hexdigest(bytes), stored.sha256
    assert_equal "image/webp", stored.content_type
    assert_equal [ stored.key ], @r2.keys
    assert_equal "image/webp", @r2.objects[stored.key][:content_type]
    assert_equal stored.sha256, @r2.objects[stored.key][:metadata]["sha256"]

    head = ImageStore.head(stored.key)
    assert_equal bytes.bytesize, head.byte_size
    assert_equal stored.sha256, head.sha256

    assert_equal bytes, ImageStore.get(stored.key, expected_size: bytes.bytesize)
    assert ImageStore.delete(stored.key)
    assert_empty @r2.keys
    assert_nil ImageStore.head(stored.key)
  end

  test "deleting an object that is already gone counts as deleted" do
    assert ImageStore.delete(ImageStore::Keys.generate(:ship))
  end

  test "the chunk form yields the same bytes and returns their count" do
    stored = ImageStore.put(kind: :boss, bytes: r2_webp(3))
    chunks = []
    count = ImageStore.get(stored.key) { |chunk| chunks << chunk }

    assert_equal stored.byte_size, count
    assert_equal r2_webp(3), chunks.join
  end

  test "the client never sends what R2 rejects: no CRC checksum, no aws-chunked body, a signed request in the region auto" do
    ImageStore.put(kind: :ship, bytes: r2_webp)
    ImageStore.get(@r2.keys.first)

    assert_empty @r2.violations
    request = @r2.requests_for(:put).first
    assert_match %r{Credential=#{R2StubHelper::KEY_ID}/\d{8}/auto/s3/aws4_request}, request.headers["authorization"]
    assert_equal "127.0.0.1:#{@r2.port}", request.headers["host"], "path-style addressing: the bucket is in the path, not the host"
    assert_match %r{\A/#{R2StubHelper::BUCKET}/images/ship/}, request.path
  end

  test "put refuses what the bytea constraints would have refused, without a request" do
    assert_equal :empty, assert_raises(ImageStore::Refused) { ImageStore.put(kind: :ship, bytes: "") }.code
    assert_equal :not_webp, assert_raises(ImageStore::Refused) { ImageStore.put(kind: :ship, bytes: "RIFF....WAVE" + "x" * 20) }.code
    assert_equal :not_webp, assert_raises(ImageStore::Refused) { ImageStore.put(kind: :ship, bytes: png_bytes) }.code
    big = "RIFF".b + [ 1 ].pack("V") + "WEBP".b + ("x" * 5_000_000)
    assert_equal :too_big, assert_raises(ImageStore::Refused) { ImageStore.put(kind: :ship, bytes: big) }.code
    avatar_big = "RIFF".b + [ 1 ].pack("V") + "WEBP".b + ("x" * 100_000)
    assert_equal :too_big, assert_raises(ImageStore::Refused) { ImageStore.put(kind: :avatar, bytes: avatar_big) }.code
    assert_equal :bad_kind, assert_raises(ImageStore::Refused) { ImageStore.put(kind: :nope, bytes: r2_webp) }.code
    assert_equal 0, @r2.request_count
  end

  test "a body of the wrong size is an error, never a picture" do
    stored = ImageStore.put(kind: :ship, bytes: r2_webp)

    @r2.corrupt(:get)
    assert_equal :size_mismatch, assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key, expected_size: stored.byte_size) }.code
    assert_equal :size_mismatch, assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key, expected_size: stored.byte_size + 5) }.code
    assert_equal r2_webp, ImageStore.get(stored.key, expected_size: stored.byte_size)
  end

  test "a missing object on get is :missing_object, and a bad key never leaves the app" do
    assert_equal :missing_object, assert_raises(ImageStore::Unavailable) { ImageStore.get(ImageStore::Keys.generate(:ship)) }.code
    before = @r2.request_count
    assert_equal :bad_key, assert_raises(ImageStore::Refused) { ImageStore.get("../etc/passwd") }.code
    assert_equal before, @r2.request_count
  end

  test "failures become codes: 500, 503, 403, a missing bucket, a timeout and a dropped socket" do
    stored = ImageStore.put(kind: :ship, bytes: r2_webp)
    @r2.fail_all(:get, status: 500)
    assert_equal :server, assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key) }.code
    @r2.clear_failures
    @r2.fail_all(:get, status: 503)
    assert_equal :server, assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key) }.code
    @r2.clear_failures
    @r2.fail_all(:get, status: 403)
    assert_equal :forbidden, assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key) }.code
    @r2.clear_failures

    ENV["R2_BUCKET"] = "some-other-bucket"
    assert_equal :no_bucket, assert_raises(ImageStore::Unavailable) { ImageStore.put(kind: :ship, bytes: r2_webp(2)) }.code
    ENV["R2_BUCKET"] = R2StubHelper::BUCKET

    ImageStore.breaker.reset! # five failures in a row opened it (see the breaker test)
    @r2.timeout(:get, times: 3)
    assert_equal :timeout, assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key) }.code
    @r2.clear_failures

    ImageStore.breaker.reset!
    @r2.drop(:get, times: 3)
    assert_equal :network, assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key) }.code
  end

  test "a single 500 is absorbed by the batch profile's retries and surfaces for the interactive one after its single retry" do
    stored = ImageStore.put(kind: :ship, bytes: r2_webp)

    @r2.fail(:get, status: 500, times: 1)
    assert_equal r2_webp, ImageStore.get(stored.key, profile: :interactive), "the interactive profile has one retry"
    assert_equal 2, @r2.requests_for(:get).size

    @r2.reset!
    @r2.put_directly(stored.key, r2_webp)
    @r2.fail(:get, status: 500, times: 2)
    assert_equal r2_webp, ImageStore.get(stored.key, profile: :batch), "the batch profile has two"
    @r2.fail(:get, status: 500, times: 2)
    assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key, profile: :interactive) }
  end

  test "a put whose bytes changed on the way is refused: the ETag must be the MD5 of what was sent" do
    @r2.corrupt(:put, times: 2)

    assert_equal :integrity, assert_raises(ImageStore::Unavailable) { ImageStore.put(kind: :ship, bytes: r2_webp) }.code
  end

  test "each_entry lists every object across pages, relative to the prefix, and only under the prefix" do
    2.times { |index| @r2.put_directly("images/ship/#{SecureRandom.uuid}.webp", r2_webp(index)) }
    @r2.put_directly("_check/other.txt", "x")

    all = ImageStore.each_entry(prefix: "images/").to_a
    assert_equal 2, all.size
    assert(all.all? { |entry| entry.key.start_with?("images/ship/") })
    assert_equal [ "_check/other.txt" ], ImageStore.each_entry(prefix: "_check/").map(&:key)
    assert_equal 3, ImageStore.each_entry.count
  end

  test "each_entry follows the continuation token" do
    1005.times { |index| @r2.put_directly("images/ship/00000000-0000-0000-0000-#{index.to_s.rjust(12, '0')}.webp", "x") }

    assert_equal 1005, ImageStore.each_entry(prefix: "images/").count
    assert_equal 2, @r2.requests_for(:get).size
    assert_equal 1000, ImageStore.each_entry(prefix: "images/", max_pages: 1).count
  end

  test "R2_PREFIX goes in front of every key inside the client and is removed again from listings, and the database key never has it" do
    ENV["R2_PREFIX"] = "staging"
    stored = ImageStore.put(kind: :ship, bytes: r2_webp)

    assert_equal [ "staging/#{stored.key}" ], @r2.keys
    assert_match(/\Aimages\//, stored.key)
    assert_equal r2_webp, ImageStore.get(stored.key)
    assert_equal [ stored.key ], ImageStore.each_entry(prefix: "images/").map(&:key)
    @r2.put_directly("outside.txt", "x")
    assert_equal [ stored.key ], ImageStore.each_entry.map(&:key), "a listing never leaves the prefix"
  end

  test "failures never put a secret, key id, bucket, account, host or object key in a message, a log or a cause" do
    stored = ImageStore.put(kind: :ship, bytes: r2_webp)
    errors = []
    log = r2_capture_log do
      @r2.fail_all(:get, status: 403)
      @r2.fail_all(:put, status: 500)
      @r2.fail_all(:delete, status: 500)
      errors << assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key) }
      errors << assert_raises(ImageStore::Unavailable) { ImageStore.put(kind: :ship, bytes: r2_webp(5)) }
      errors << assert_raises(ImageStore::Unavailable) { ImageStore.delete(stored.key) }
    end

    secrets = [ R2StubHelper::SECRET, R2StubHelper::KEY_ID, R2StubHelper::BUCKET, "127.0.0.1", @r2.port.to_s, stored.key, "AccessDenied" ]
    secrets.each do |secret|
      assert_not_includes log, secret
      errors.each do |error|
        assert_not_includes error.message, secret
        assert_nil error.cause, "the SDK's own error (with its message) is not kept"
      end
    end
    assert_includes log, "ImageStore: put failed kind=ship code=server"
  end
end
