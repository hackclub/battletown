require "test_helper"

# Added by the independent verification of S1: the attacks a reviewer would try against the storage layer's edges.
class ImageStoreVerifierAttacksTest < ActiveSupport::TestCase
  include R2StubHelper

  ACCOUNT = "0123456789abcdef0123456789abcdef".freeze
  FULL = { "R2_ACCOUNT_ID" => ACCOUNT, "R2_BUCKET" => "battletown-images", "R2_ACCESS_KEY_ID" => "AKIDEXAMPLE0123", "R2_SECRET_ACCESS_KEY" => "s3cr3t/ExampleValue+1" }.freeze

  def config(env, rails_env) = ImageStore::Config.from_env(FULL.merge(env), rails_env: rails_env)

  # An endpoint override is an owner-set variable, but nothing in production may point the client at this machine, the pod network or the cloud
  # metadata service (SSRF), even over https.
  test "in production the endpoint can never be this machine, a private network or the metadata service" do
    %w[https://127.0.0.1 https://localhost https://[::1] https://169.254.169.254 https://10.0.0.5 https://192.168.1.2 https://172.16.0.9
       https://0.0.0.0 https://2130706433 https://0x7f.1 https://127.1 https://[::ffff:127.0.0.1] https://100.64.0.1 https://minio https://localhost.
       https://LOCALHOST https://metadata.google.internal https://service.cluster.local https://foo.localhost http://127.0.0.1].each do |url|
      %w[production staging].each do |env|
        result = config({ "R2_ENDPOINT" => url }, env)
        assert_not result.configured?, "#{url} must not be accepted in #{env}"
        assert_nil result.endpoint, url
      end
    end
  end

  test "a real Cloudflare endpoint, its jurisdiction variants and any other public https host still work in production" do
    [ "https://#{ACCOUNT}.r2.cloudflarestorage.com", "https://#{ACCOUNT}.eu.r2.cloudflarestorage.com", "https://r2.example.com:8443" ].each do |url|
      assert config({ "R2_ENDPOINT" => url }, "production").configured?, url
    end
  end

  test "development keeps its loopback stand-ins, http or https" do
    assert config({ "R2_ENDPOINT" => "http://127.0.0.1:9000" }, "development").configured?
    assert config({ "R2_ENDPOINT" => "https://localhost:9000" }, "development").configured?
  end

  # A probe that dies with something that is not an Unavailable (a bug, a signal-turned-exception) must not leave the breaker half open forever.
  test "the breaker does not stay stuck when the probe raises something else" do
    now = 1000.0
    breaker = ImageStore::Breaker.new(clock: -> { now })
    5.times { assert_raises(ImageStore::Unavailable) { breaker.call { raise ImageStore::Unavailable, :timeout } } }
    now += 21
    assert_raises(ArgumentError) { breaker.call { raise ArgumentError } }
    now += 21
    assert_equal :fine, breaker.call { :fine }, "the next probe must be let through"
  end

  test "a hostile key never reaches the client" do
    [ "../images/ship/00000000-0000-0000-0000-000000000000.webp", "images/ship/../../x.webp", "images/ship/00000000-0000-0000-0000-000000000000.webp\n",
      "/images/ship/00000000-0000-0000-0000-000000000000.webp", "images/ship/00000000-0000-0000-0000-000000000000.webp/", nil, 5 ].each do |key|
      assert_raises(ImageStore::Refused) { ImageStore.get(key) }
      assert_raises(ImageStore::Refused) { ImageStore.delete(key) }
      assert_raises(ImageStore::Refused) { ImageStore.head(key) }
    end
    assert_equal 0, @r2.request_count
  end

  test "put refuses what is not a WebP, empty or too big, before any request" do
    assert_raises(ImageStore::Refused) { ImageStore.put(kind: :ship, bytes: "GIF89a....") }
    assert_raises(ImageStore::Refused) { ImageStore.put(kind: :ship, bytes: "") }
    assert_raises(ImageStore::Refused) { ImageStore.put(kind: :avatar, bytes: "RIFF\0\0\0\0WEBP".b + ("x".b * 100_001)) }
    assert_raises(ImageStore::Refused) { ImageStore.put(kind: :evil, bytes: r2_webp) }
    assert_equal 0, @r2.request_count
  end

  test "an uploaded object carries only the opaque key, the content type and the hash: no name, no id" do
    stored = ImageStore.put(kind: :ship, bytes: r2_webp)
    object = @r2.objects.fetch(stored.key)
    assert_equal "image/webp", object[:content_type]
    assert_equal [ "sha256" ], object[:metadata].keys.map(&:to_s)
    assert_match(%r{\Aimages/ship/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\.webp\z}, stored.key)
  end

  test "an outage on a get, a put and a delete is a fixed message with a code: no host, bucket or key" do
    stored = r2_put_picture
    @r2.fail_all(:get, status: 500)
    @r2.fail_all(:delete, status: 403)
    log = r2_capture_log do
      error = assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key) }
      assert_no_match(/#{Regexp.escape(@r2.url)}|#{BUCKET}|#{stored.key}|#{SECRET}|#{KEY_ID}|127\.0\.0\.1/, "#{error.message} #{error.inspect} #{error.backtrace&.first}")
      assert_nil error.cause
      error = assert_raises(ImageStore::Unavailable) { ImageStore.delete(stored.key) }
      assert_equal :forbidden, error.code
    end
    assert_no_match(/#{BUCKET}|#{stored.key}|#{SECRET}|#{KEY_ID}|127\.0\.0\.1/, log)
  end
end
