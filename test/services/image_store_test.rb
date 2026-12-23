require "test_helper"

class ImageStoreTest < ActiveSupport::TestCase
  include R2StubHelper

  test "flag off: Postgres, whatever R2's state, and no request is ever made" do
    assert_equal :postgres, ImageStore.write_mode
    assert_equal :postgres, ImageStore.write_mode(users(:onboarded))
    ENV.delete("R2_BUCKET")
    assert_equal :postgres, ImageStore.write_mode, "unconfigured and off is exactly how development and test work"
    assert_equal 0, @r2.request_count
  end

  test "flag on and configured: R2" do
    r2_flag_on { assert_equal :r2, ImageStore.write_mode }
  end

  test "flag on and not configured fails closed, with a code, instead of quietly writing to Postgres" do
    ENV.delete("R2_SECRET_ACCESS_KEY")
    r2_flag_on do
      error = assert_raises(ImageStore::NotConfigured) { ImageStore.write_mode }
      assert_equal :not_configured, error.code
      assert_equal "image storage: not_configured", error.message
    end
  end

  test "put when not configured raises NotConfigured and logs the code at error level, never a setting" do
    ENV.delete("R2_BUCKET")
    log = r2_capture_log { assert_raises(ImageStore::NotConfigured) { ImageStore.put(kind: :ship, bytes: r2_webp) } }

    assert_includes log, "ImageStore: put failed kind=ship code=not_configured"
    assert_match(/ERROR/, log)
    assert_equal 0, @r2.request_count
  end

  test "the dogfood group: the flag on for admins only sends staff uploads to R2" do
    admin = users(:onboarded)
    teen = users(:new_user)
    ENV["ADMIN_HCA_UIDS"] = admin.hca_uid
    Flipper.enable_group(:r2_storage, :admins)

    assert_equal :r2, ImageStore.write_mode(admin)
    assert_equal :postgres, ImageStore.write_mode(teen)
    assert_equal :postgres, ImageStore.write_mode
  end

  test "check! does the whole round trip under _check/ and leaves nothing behind" do
    steps = ImageStore.check!

    assert_equal %i[put head get list delete gone], steps.keys
    assert(steps.values.all? { |state| state == :ok })
    assert_empty @r2.keys
    assert_equal [ "_check/" ], @r2.requests_for(:put).map { |request| request.path[%r{/#{R2StubHelper::BUCKET}/(_check/)}, 1] }
  end

  test "check! raises the failing step with its code and still tries to delete" do
    r2_fast_timeouts
    @r2.fail_all(:get, status: 403)

    error = assert_raises(ImageStore::Unavailable) { ImageStore.check! }

    assert_equal :get, error.step
    assert_equal :forbidden, error.code
    assert_empty @r2.keys
  end

  test "check! when not configured raises NotConfigured" do
    ENV.delete("R2_BUCKET")
    assert_raises(ImageStore::NotConfigured) { ImageStore.check! }
  end

  test "the SDK's newer default checksums are rejected by the stub, which is what proves the client's when_required settings" do
    require "aws-sdk-s3"
    defaults = Aws::S3::Client.new(region: "auto", endpoint: @r2.url, force_path_style: true, credentials: Aws::Credentials.new(R2StubHelper::KEY_ID, "x"), max_attempts: 1)
    assert_raises(Aws::S3::Errors::InvalidRequest) { defaults.put_object(bucket: R2StubHelper::BUCKET, key: "k", body: "abc") }
    assert_equal 1, @r2.violations.size
    @r2.violations.clear # expected here; the helper's teardown fails a test that leaves any
  end

  test "an unsigned request is refused by the stub" do
    require "net/http"
    response = Net::HTTP.get_response(URI("#{@r2.url}/#{R2StubHelper::BUCKET}/images/ship/x"))
    assert_equal "403", response.code
  end

  test "without a config the memoized client is rebuilt when the environment changes" do
    first = ImageStore.client
    assert_same first, ImageStore.client
    ENV["R2_BUCKET"] = "another-bucket"
    assert_not_same first, ImageStore.client
  end

  test "the SDK is not loaded until R2 is first used" do
    script = 'require "bundler/setup"; ENV["RAILS_ENV"]="test"; require "./config/environment"; Rails.application.eager_load!; puts defined?(Aws::S3::Client) ? "loaded" : "not loaded"'
    output = IO.popen({ "TEST_DB_SUFFIX" => ENV["TEST_DB_SUFFIX"].to_s, "PARALLEL_WORKERS" => "1" }, [ "ruby", "-e", script ], chdir: Rails.root.to_s, err: File::NULL, &:read)
    assert_equal "not loaded", output.strip
  end
end
