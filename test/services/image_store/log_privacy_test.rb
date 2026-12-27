require "test_helper"

class ImageStoreLogPrivacyTest < ActiveSupport::TestCase
  include R2StubHelper

  test "the credentials and the object keys are filtered from parameters and SQL bind values, under every name they have" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    names = %w[storage_key image_storage_key picture_storage_key art_storage_key object_key access_key_id secret_access_key R2_SECRET_ACCESS_KEY R2_ACCESS_KEY_ID]

    filtered = filter.filter(names.index_with { "images/ship/#{SecureRandom.uuid}.webp" })

    names.each { |name| assert_equal "[FILTERED]", filtered[name], name }
  end

  test "a whole upload-failure story leaves no setting, key, bucket or host in the log, and R2 SQL is filtered too" do
    r2_fast_timeouts
    log = r2_capture_log do
      stored = ImageStore.put(kind: :ship, bytes: r2_webp)
      @r2.fail_all(:get, status: 503)
      @r2.fail_all(:delete, status: 403)
      assert_raises(ImageStore::Unavailable) { ImageStore.get(stored.key) }
      assert_raises(ImageStore::Unavailable) { ImageStore.delete(stored.key) }
      ImageStore::Deletions.enqueue([ stored.key ])
      @r2.clear_failures
      @r2.fail_all(:delete, status: 500)
      ImageStore::Deletions.drain
      @stored = stored
    end

    [ R2StubHelper::SECRET, R2StubHelper::KEY_ID, R2StubHelper::BUCKET, "127.0.0.1", @r2.port.to_s, @stored.key, @stored.sha256 ].each do |secret|
      assert_not_includes log, secret
    end
    assert_includes log, "ImageStore: delete failed code=server attempts=1"
  end
end
