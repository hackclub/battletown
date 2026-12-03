require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/admin_sign_in"

# The boss picture library with the R2 option: where uploads go, what a failed put does, how pictures are served from either place (the staff
# thumbnail and the public boss route), and that deleting a picture queues its object. Only the local FakeR2 is ever contacted.
class R2BossImagesTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include AdminSignIn
  include R2StubHelper

  PATH = "/admin/bosses/images".freeze

  setup do
    Flipper.disable(:live_updates_paused)
    r2_fast_timeouts
  end

  def png(name, color = [ 200, 40, 40 ], width: 40, height: 20) = upload_file(png_bytes(width, height, color), name: name)

  def add(files, alt: nil)
    fields = { files: files }
    fields[:alt] = alt unless alt.nil?
    post PATH, params: { boss_image: fields }
  end

  def pending_keys = R2Deletion.pending.pluck(:object_key)

  def gets_so_far = @r2.requests_for(:get).size

  # A library picture kept in R2 (what a flag-on upload makes).
  def r2_image(seed = 1, alt: "A boss in R2", enabled: true)
    stored = r2_put_picture(:boss, seed)
    BossImage.create!(content: nil, storage_key: stored.key, storage_content_type: stored.content_type, width: 8 + seed, height: 6, byte_size: stored.byte_size,
                      sha256: stored.sha256, alt: alt, enabled: enabled)
  end

  # --- uploading ---

  test "flag off with R2 configured: pictures go to Postgres and R2 sees no request" do
    as_admin
    add([ png("a.png"), png("b.png", [ 10, 200, 30 ]) ])

    assert_equal 2, BossImage.count
    assert(BossImage.all.all? { |image| image.content.present? && image.storage_key.nil? })
    assert_equal 0, @r2.request_count
  end

  test "flag on: every picture is put to R2, the row keeps only the key, size and hash, and the audit row has no key" do
    as_admin
    r2_flag_on { add([ png("secret-castle.png"), png("b.png", [ 10, 200, 30 ]) ], alt: "A castle") }

    assert_redirected_to PATH
    images = BossImage.order(:id).to_a
    assert_equal 2, images.size
    assert(images.all? { |image| image.content.nil? && image.storage_content_type == "image/webp" && ImageStore::Keys.valid?(image.storage_key) })
    assert_equal images.map(&:storage_key).sort, @r2.keys
    images.each do |image|
      body = @r2.objects.fetch(image.storage_key)[:body]
      assert_equal image.sha256, Digest::SHA256.hexdigest(body)
      assert_equal image.byte_size, body.bytesize
    end
    assert_not_includes @r2.keys.join(" "), "secret-castle"
    assert_not_includes AdminAuditEvent.where(action: "boss_image_added").map { |event| event.metadata.to_json }.join, "images/boss"
    assert_not_includes AdminAuditEvent.where(action: "boss_image_added").map { |event| event.metadata.to_json }.join, "secret-castle"
  end

  test "flag on: the puts happen before the library lock's transaction opens" do
    as_admin
    original = ImageStore.method(:put)
    depth = []
    base = BossImage.connection.open_transactions
    watching = lambda do |**args|
      depth << BossImage.connection.open_transactions
      original.call(**args)
    end

    stub_method(ImageStore, :put, watching) { r2_flag_on { add([ png("a.png"), png("b.png", [ 10, 200, 30 ]) ]) } }

    assert_equal [ base, base ], depth, "a put inside the library lock's transaction would hold the lock across the network"
  end

  test "flag on: one picture failing to put is listed and the others are saved" do
    as_admin
    original = ImageStore.method(:put)
    calls = 0
    flaky = lambda do |**args|
      calls += 1
      raise ImageStore::Unavailable, :timeout if calls == 2

      original.call(**args)
    end

    stub_method(ImageStore, :put, flaky) { r2_flag_on { add([ png("a.png"), png("b.png", [ 10, 200, 30 ]), png("c.png", [ 20, 20, 220 ]) ]) } }

    assert_redirected_to PATH
    assert_equal 2, BossImage.count
    assert_match(/Not added: Picture 2 \(b\.png\): couldn't be saved to image storage \(timeout\)\. Try again\./, flash[:alert])
    assert_equal BossImage.pluck(:storage_key).sort, @r2.keys
  end

  test "flag on, every put failing: nothing is saved and the reasons are shown" do
    as_admin
    @r2.fail_all(:put, status: 403)

    r2_flag_on { add([ png("a.png") ]) }

    assert_response :unprocessable_content
    assert_equal 0, BossImage.count
    assert_match(/couldn't be saved to image storage \(forbidden\)/, CGI.unescapeHTML(response.body))
    assert_empty @r2.keys
  end

  test "flag on but R2 not configured: the whole upload is refused with a clear message, loudly logged, and nothing is saved anywhere" do
    as_admin
    ENV.delete("R2_BUCKET")
    ImageStore.reset!

    log = r2_capture_log { r2_flag_on { add([ png("a.png"), png("b.png", [ 10, 200, 30 ]) ]) } }

    assert_response :unprocessable_content
    assert_match(/Image storage \(R2\) is switched on but not configured\. Nothing was saved\./, response.body)
    assert_equal 0, BossImage.count
    assert_equal 0, @r2.request_count
    assert_match(/not configured code=not_configured/, log)
  end

  test "a picture already in the library, or the same file twice in one upload, is not put again" do
    as_admin
    r2_flag_on { add([ png("a.png") ]) }
    puts_before = @r2.requests_for(:put).size

    r2_flag_on { add([ png("again.png"), png("b.png", [ 10, 200, 30 ]), png("b-again.png", [ 10, 200, 30 ]) ]) }

    assert_equal 2, BossImage.count
    assert_equal puts_before + 1, @r2.requests_for(:put).size, "only the one new picture is put"
    assert_match(/Already in the library/, flash[:alert])
    assert_empty pending_keys
  end

  test "objects the save did not use (the library filled up meanwhile) are queued for deletion" do
    as_admin
    full = ->(&block) { block.call(0) }

    stub_method(BossImage, :with_library_lock, full) { r2_flag_on { add([ png("a.png") ]) } }

    assert_response :unprocessable_content
    assert_equal 0, BossImage.count
    assert_equal 1, @r2.keys.size
    assert_equal @r2.keys, pending_keys
    ImageStore::Deletions.drain
    assert_empty @r2.keys
  end

  test "dogfood group: a staff upload goes to R2 while a flag for admins only is on" do
    Flipper.enable_group(:r2_storage, :admins)
    as_admin
    add([ png("a.png") ])

    assert_predicate BossImage.last.storage_key, :present?
    assert_equal 1, @r2.keys.size
  end

  # --- editing and deleting ---

  test "changing the description or switching a picture off enqueues nothing" do
    image = r2_image
    as_admin

    patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "New words", enabled: "0", lock_version: image.lock_version } }

    assert_response :redirect
    assert_equal "New words", image.reload.alt
    assert_empty pending_keys
    assert_equal 1, @r2.keys.size
  end

  test "deleting an unused picture queues its object, and the drain removes it" do
    image = r2_image
    key = image.storage_key
    as_admin

    delete "#{PATH}/#{image.id}"

    assert_equal 0, BossImage.count
    assert_equal [ key ], pending_keys
    ImageStore::Deletions.drain
    assert_empty @r2.keys
  end

  test "deleting a picture a boss used is refused and queues nothing" do
    image = r2_image
    make_boss(boss_image: image)
    as_admin

    delete "#{PATH}/#{image.id}"

    assert_equal 1, BossImage.count
    assert_empty pending_keys
    assert_equal 1, @r2.keys.size
  end

  test "deleting a Postgres picture queues nothing" do
    image = make_boss_image
    as_admin

    delete "#{PATH}/#{image.id}"

    assert_equal 0, BossImage.count
    assert_empty pending_keys
  end

  # --- the staff thumbnail ---

  test "the staff thumbnail of an R2 picture has the same headers, and a repeat with the ETag is a 304 with no R2 request" do
    image = r2_image(3)
    as_admin

    get "#{PATH}/#{image.id}"

    assert_response :success
    assert_equal r2_webp(3), response.body.b
    assert_equal "image/webp", response.media_type
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_equal "sandbox", response.headers["Content-Security-Policy"]
    cache = response.headers["Cache-Control"].to_s
    assert_includes cache, "max-age=86400"
    assert_includes cache, "private"
    assert_not_includes cache, "public"
    gets = gets_so_far

    get "#{PATH}/#{image.id}", headers: { "If-None-Match" => response.headers["ETag"] }

    assert_response :not_modified
    assert_equal gets, gets_so_far
  end

  test "the staff thumbnail is staff only, and a stranger's request never reaches R2" do
    image = r2_image
    get "#{PATH}/#{image.id}"
    assert_response :not_found
    sign_in_as users(:new_user)
    get "#{PATH}/#{image.id}"
    assert_response :not_found
    assert_equal 0, gets_so_far
  end

  test "the staff thumbnail with R2 down is a bare 503 with Retry-After and no caching, never a 404" do
    image = r2_image
    as_admin
    @r2.fail_all(:get, status: 500)

    get "#{PATH}/#{image.id}"

    assert_response :service_unavailable
    assert_equal "5", response.headers["Retry-After"]
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_nil response.headers["ETag"]
    assert_empty response.body

    @r2.clear_failures
    ImageStore.reset!
    get "#{PATH}/#{image.id}"
    assert_response :success
  end

  test "the library page lists R2 pictures without reading any bytes" do
    r2_image(1)
    r2_image(2)
    as_admin

    get PATH

    assert_response :success
    assert_equal 0, gets_so_far
    assert_not_includes response.body, @r2.url
    assert_not_includes response.body, "images/boss/"
  end

  # --- the public boss picture ---

  test "a boss's picture from R2 is served to anyone with a private day-long cache, and a 304 needs no R2 request" do
    image = r2_image(4)
    boss = make_boss(boss_image: image)

    get boss.art_path

    assert_response :success
    assert_equal r2_webp(4), response.body.b
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_equal "sandbox", response.headers["Content-Security-Policy"]
    cache = response.headers["Cache-Control"].to_s
    assert_includes cache, "max-age=86400"
    assert_includes cache, "private"
    assert_not_includes cache, "public"
    assert_nil response.headers["Set-Cookie"]
    gets = gets_so_far

    get boss.art_path, headers: { "If-None-Match" => response.headers["ETag"] }

    assert_response :not_modified
    assert_equal gets, gets_so_far
  end

  test "a boss's picture with R2 down is a 503 with Retry-After, and the page address still works afterwards" do
    boss = make_boss(boss_image: r2_image(4))
    @r2.fail_all(:get, status: 500)

    get boss.art_path

    assert_response :service_unavailable
    assert_equal "5", response.headers["Retry-After"]
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_empty response.body

    @r2.clear_failures
    ImageStore.reset!
    get boss.art_path
    assert_response :success
  end

  test "a boss with a Postgres picture is served as ever and R2 is never asked" do
    image = make_boss_image
    boss = make_boss(boss_image: image)

    get boss.art_path

    assert_response :success
    assert_equal BossImage.content_for(image.id), response.body.b
    assert_equal 0, @r2.request_count
  end

  test "an unknown boss and a boss without a picture are the plain 404 and R2 is never asked" do
    get "/bosses/0/art"
    assert_response :not_found
    boss = make_boss
    get "/bosses/#{boss.id}/art"
    assert_response :not_found
    assert_equal 0, gets_so_far
  end
end
