require "test_helper"

# A throwaway controller that serves a boss picture through ServesStoredImages, with a route that exists only for this test.
class StoredImagesProbeController < ActionController::Base
  include ServesStoredImages

  def show
    row = BossImage.without_content.find(params[:id])
    expires_in 1.day, public: false # what the real controllers set first: a 503 must wipe it
    return unless stale?(etag: row.sha256, public: false) # ... and the ETag of the conditional GET, set before the bytes are read
    send_data stored_image_bytes(ImageStore::Slots::BOSS, row), type: "image/webp", disposition: "inline"
  end
end

class ServesStoredImagesTest < ActionDispatch::IntegrationTest
  include R2StubHelper

  setup do
    Rails.application.routes.draw { get "/stored-image-probe/:id", to: "stored_images_probe#show" }
    ImageStore::Config.override(connect_timeout: 1, read_timeout: 0.4)
  end

  teardown { Rails.application.reload_routes! }

  def r2_row(seed = 1)
    stored = r2_put_picture(:boss, seed)
    BossImage.create!(content: nil, storage_key: stored.key, storage_content_type: stored.content_type, width: 8, height: 6, byte_size: stored.byte_size, sha256: stored.sha256, alt: "A boss")
  end

  test "an R2 picture is served from the bucket" do
    row = r2_row

    get "/stored-image-probe/#{row.id}"

    assert_response :success
    assert_equal r2_webp(1), response.body
  end

  test "a conditional GET with the row's sha256 as ETag is a 304 and never calls R2" do
    row = r2_row
    get "/stored-image-probe/#{row.id}"
    etag = response.headers["ETag"]
    assert_predicate etag, :present?
    gets = @r2.requests_for(:get).size

    get "/stored-image-probe/#{row.id}", headers: { "If-None-Match" => etag }

    assert_response :not_modified
    assert_equal gets, @r2.requests_for(:get).size
    assert_no_match(/\bpublic\b/, response.headers["Cache-Control"].to_s)
  end

  test "a Postgres picture is served as before, with no request to R2" do
    bytes = r2_webp(2)
    row = BossImage.create!(content: bytes, width: 9, height: 6, byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes), alt: "A boss")

    get "/stored-image-probe/#{row.id}"

    assert_response :success
    assert_equal bytes, response.body
    assert_equal 0, @r2.request_count
  end

  test "when R2 fails the answer is a bare 503 with Retry-After: no body, no ETag, no Last-Modified, nothing cached, nothing leaked" do
    row = r2_row
    @r2.fail_all(:get, status: 500)

    log = r2_capture_log { get "/stored-image-probe/#{row.id}" }

    assert_response :service_unavailable
    assert_equal "5", response.headers["Retry-After"]
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_empty response.body
    assert_nil response.headers["ETag"]
    assert_nil response.headers["Last-Modified"]
    assert_nil response.headers["Expires"]
    assert_nil response.headers["Content-Disposition"]
    assert_not_includes response.headers.values.join(" "), "127.0.0.1"
    assert_includes log, "ImageStore: unavailable code=server"
    assert_not_includes log, row.storage_key
  end

  test "every failure is a 503, never a 404 and never another picture: timeout, forbidden, a missing object, a wrong size, the breaker" do
    row = r2_row

    @r2.timeout(:get, times: 3)
    get "/stored-image-probe/#{row.id}"
    assert_response :service_unavailable

    @r2.clear_failures
    @r2.fail_all(:get, status: 403)
    get "/stored-image-probe/#{row.id}"
    assert_response :service_unavailable

    @r2.clear_failures
    ImageStore.breaker.reset!
    @r2.delete_directly(row.storage_key)
    get "/stored-image-probe/#{row.id}"
    assert_response :service_unavailable, "an object that is missing is an outage of that picture, not a 404 for the page"

    @r2.put_directly(row.storage_key, r2_webp(1) + "x".b)
    get "/stored-image-probe/#{row.id}"
    assert_response :service_unavailable
  end

  test "after R2 recovers the same URL is a 200 again" do
    row = r2_row
    @r2.fail(:get, status: 500, times: 2)
    get "/stored-image-probe/#{row.id}"
    assert_response :service_unavailable

    get "/stored-image-probe/#{row.id}"
    assert_response :success
    assert_equal r2_webp(1), response.body
  end

  test "a row that vanished is a 404" do
    row = r2_row
    id = row.id
    row.delete

    get "/stored-image-probe/#{id}"
    assert_response :not_found
  end

  test "R2 not configured is also a 503 for a keyed row, not a crash" do
    row = r2_row
    ENV.delete("R2_BUCKET")

    get "/stored-image-probe/#{row.id}"
    assert_response :service_unavailable
    assert_equal "5", response.headers["Retry-After"]
  end
end
