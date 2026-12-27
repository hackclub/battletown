require "test_helper"
require_relative "../support/shop_helper"

# Shop item pictures with the R2 option: the admin form's upload, replace and remove (what each puts and queues), and the public picture route
# served from either place (including the cutout, which is cached by the picture's hash). Only the local FakeR2 is ever contacted.
class R2ShopItemImagesTest < ActionDispatch::IntegrationTest
  include R2StubHelper
  include ShopTestHelper

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    @admin = users(:onboarded)
    r2_fast_timeouts
  end

  teardown do
    Rails.cache = @original_cache
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def admin!
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    sign_in_as @admin
  end

  def item_params(**overrides)
    { shop_item: { key: "pixel_pin", name: "Pixel pin", description: "A tiny pin.", emoji: "📌", coins: "25", tier: "shop", position: "", active: "1" }.merge(overrides) }
  end

  def picture(seed = 1, name: "pin.png") = upload_file(png_bytes(40 + seed, 40, [ seed * 20 % 256, 90, 140 ]), name: name)

  def body_text = CGI.unescapeHTML(response.body)

  def pending_keys = R2Deletion.pending.pluck(:object_key)

  def gets_so_far = @r2.requests_for(:get).size

  def processed_for(seed) = ShipImages::Processor.call(picture(seed), config: ShopItems::Config.current)

  # An item whose picture is in R2 (made by attaching with the flag on).
  def r2_item(seed = 1, item: shop_items(:poster))
    r2_flag_on { item.attach_image(processed_for(seed)) }
    item.save!
    item
  end

  def create_pin_with_picture(seed = 1)
    r2_flag_on { post "/admin/shop", params: item_params(image: picture(seed)) }
    ShopItem.find_by!(key: "pixel_pin")
  end

  # --- the admin form ---

  test "flag off with R2 configured: a picture goes to Postgres and R2 sees no request" do
    admin!
    post "/admin/shop", params: item_params(image: picture)

    item = ShopItem.find_by!(key: "pixel_pin")
    assert_not_nil item.image_content
    assert_nil item.image_storage_key
    assert_equal 0, @r2.request_count
  end

  test "flag on: the picture is put to R2, the item keeps only the key and facts, and the audit row has no key" do
    admin!
    item = create_pin_with_picture(1)

    assert_redirected_to "/admin/shop"
    assert_nil item.image_content
    assert_equal "image/webp", item.image_storage_content_type
    assert ImageStore::Keys.valid?(item.image_storage_key)
    assert_equal [ item.image_storage_key ], @r2.keys
    body = @r2.objects.values.first[:body]
    assert_equal item.image_sha256, Digest::SHA256.hexdigest(body)
    assert_equal item.image_byte_size, body.bytesize
    assert_equal [ item.image_width, item.image_height ], Vips::Image.webpload_buffer(body).then { |image| [ image.width, image.height ] }
    assert_predicate item, :image?
    assert_equal item.image_path, Prize.find("pixel_pin").image
    audit = AdminAuditEvent.where(action: "shop_item_created").last
    assert_equal true, audit.metadata["picture"]
    assert_not_includes audit.metadata.to_json, "images/shop"
    assert_not_includes @r2.keys.join(" "), "pin.png"
  end

  test "flag on: the put happens before the save transaction opens" do
    admin!
    original = ImageStore.method(:put)
    depth = []
    base = ShopItem.connection.open_transactions
    stub_method(ImageStore, :put, ->(**args) { depth << ShopItem.connection.open_transactions; original.call(**args) }) do
      r2_flag_on { post "/admin/shop", params: item_params(image: picture) }
    end

    assert_equal [ base ], depth
  end

  test "flag on: replacing the picture queues the old object after the commit, audits 'picture' and no key, and the drain removes only the old one" do
    admin!
    item = create_pin_with_picture(1)
    old_key = item.image_storage_key

    r2_flag_on { patch "/admin/shop/pixel_pin", params: { shop_item: { image: picture(2), lock_version: item.lock_version } } }

    fresh = ShopItem.find_by!(key: "pixel_pin")
    assert_not_equal old_key, fresh.image_storage_key
    assert_not_equal item.image_sha256, fresh.image_sha256
    assert_equal [ old_key ], pending_keys
    assert_equal 2, @r2.keys.size
    assert_equal({ "changed" => "picture" }, AdminAuditEvent.where(action: "shop_item_updated").last.metadata)
    ImageStore::Deletions.drain
    assert_equal [ fresh.image_storage_key ], @r2.keys
    assert_not_equal item.image_path, fresh.image_path
  end

  test "flag on: removing the picture clears the item and queues the object" do
    admin!
    item = create_pin_with_picture(1)
    key = item.image_storage_key

    patch "/admin/shop/pixel_pin", params: { shop_item: { remove_image: "1", lock_version: item.lock_version } }

    fresh = ShopItem.find_by!(key: "pixel_pin")
    assert_not_predicate fresh, :image?
    assert_nil fresh.image_storage_key
    assert_nil fresh.image_storage_content_type
    assert_nil fresh.image_width
    assert_equal [ key ], pending_keys
    assert_nil Prize.find("pixel_pin").image
    assert_equal({ "changed" => "picture" }, AdminAuditEvent.where(action: "shop_item_updated").last.metadata)
    ImageStore::Deletions.drain
    assert_empty @r2.keys
  end

  test "replacing an R2 picture with the flag off writes it to Postgres, clears the key and queues the old object" do
    admin!
    item = create_pin_with_picture(1)
    key = item.image_storage_key

    patch "/admin/shop/pixel_pin", params: { shop_item: { image: picture(2), lock_version: item.lock_version } }

    fresh = ShopItem.find_by!(key: "pixel_pin")
    assert_nil fresh.image_storage_key
    assert_not_nil fresh.image_content
    assert_equal [ key ], pending_keys
  end

  test "an edit that changes no picture enqueues nothing and puts nothing" do
    admin!
    item = create_pin_with_picture(1)
    puts_before = @r2.requests_for(:put).size

    patch "/admin/shop/pixel_pin", params: { shop_item: { name: "Pixel pin 2", lock_version: item.lock_version } }

    assert_equal puts_before, @r2.requests_for(:put).size
    assert_empty pending_keys
    assert_equal item.image_storage_key, ShopItem.find_by!(key: "pixel_pin").image_storage_key
  end

  test "flag on, R2 refusing the put: nothing is saved, the item keeps its picture, and staff see the code" do
    admin!
    item = create_pin_with_picture(1)
    @r2.fail_all(:put, status: 403)

    log = r2_capture_log { r2_flag_on { patch "/admin/shop/pixel_pin", params: { shop_item: { name: "Changed", image: picture(2), lock_version: item.lock_version } } } }

    assert_response :unprocessable_content
    assert_match(/We couldn't save your picture just now, so nothing was saved\. Please try again in a minute\. \(image storage: forbidden\)/, body_text)
    fresh = ShopItem.find_by!(key: "pixel_pin")
    assert_equal "Pixel pin", fresh.name
    assert_equal item.image_storage_key, fresh.image_storage_key
    assert_empty pending_keys
    assert_match(/ImageStore: put failed kind=shop code=forbidden/, log)
  end

  test "flag on but R2 not configured: the form says so and nothing is saved" do
    admin!
    ENV.delete("R2_BUCKET")
    ImageStore.reset!

    log = r2_capture_log { r2_flag_on { post "/admin/shop", params: item_params(image: picture) } }

    assert_response :unprocessable_content
    assert_match(/Image storage \(R2\) is switched on but not configured\. Nothing was saved\./, body_text)
    assert_nil ShopItem.find_by(key: "pixel_pin")
    assert_equal 0, @r2.request_count
    assert_match(/not configured code=not_configured/, log)
  end

  test "a save that fails after the put (a stale form) queues the new object and keeps the old picture" do
    admin!
    item = create_pin_with_picture(1)
    old_key = item.image_storage_key
    ShopItem.where(key: "pixel_pin").update_all("lock_version = lock_version + 1")

    r2_flag_on { patch "/admin/shop/pixel_pin", params: { shop_item: { image: picture(2), lock_version: item.lock_version } } }

    assert_equal old_key, ShopItem.find_by!(key: "pixel_pin").image_storage_key
    assert_equal 2, @r2.keys.size
    assert_equal [ (@r2.keys - [ old_key ]).first ], pending_keys
    ImageStore::Deletions.drain
    assert_equal [ old_key ], @r2.keys
  end

  test "a save that fails validation after the put queues the new object" do
    admin!

    r2_flag_on { post "/admin/shop", params: item_params(coins: "0", image: picture) }

    assert_response :unprocessable_content
    assert_nil ShopItem.find_by(key: "pixel_pin")
    assert_equal 1, @r2.keys.size
    assert_equal @r2.keys, pending_keys
  end

  test "dogfood group: staff pictures go to R2 while the flag is on for admins only" do
    Flipper.enable_group(:r2_storage, :admins)
    admin!
    post "/admin/shop", params: item_params(image: picture)

    assert_predicate ShopItem.find_by!(key: "pixel_pin").image_storage_key, :present?
  end

  # --- the public picture ---

  test "an R2 picture is served to anyone with the same headers as a Postgres one" do
    item = r2_item(1)

    get item.image_path

    assert_response :success
    assert_equal "image/webp", response.media_type
    assert_equal item.image_bytes, response.body.b
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_equal "sandbox", response.headers["Content-Security-Policy"]
    assert_equal "inline", response.headers["Content-Disposition"].to_s.split(";").first
    cache = response.headers["Cache-Control"].to_s
    assert_includes cache, "max-age=86400"
    assert_includes cache, "private"
    assert_not_includes cache, "public"
    assert_predicate response.headers["ETag"], :present?
    assert_nil response.headers["Set-Cookie"]
    assert_nil response.headers["Location"]
    assert_not_includes response.headers.to_h.values.join(" "), @r2.url
  end

  test "a keyed item is served from R2 with the flag off, and its retained bytes are not the source" do
    item = r2_item(1)
    retained = item.image_bytes.dup.tap { |bytes| bytes.setbyte(bytes.bytesize - 1, bytes.getbyte(bytes.bytesize - 1) ^ 1) }
    @r2.put_directly(item.image_storage_key, retained)

    get item.image_path

    assert_equal retained, response.body.b
  end

  test "a matching ETag is a 304 with no R2 request and no bytes read" do
    item = r2_item(1)
    get item.image_path
    etag = response.headers["ETag"]
    gets = gets_so_far
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/"shop_items"\."image_content"/) }

    get item.image_path, headers: { "If-None-Match" => etag }
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_response :not_modified
    assert_empty response.body
    assert_equal gets, gets_so_far
    assert_empty statements
  end

  test "a Postgres picture is served as before and R2 is never asked" do
    item = shop_items(:poster)
    processed = processed_for(1)
    item.attach_image(processed)
    item.save!

    get item.image_path

    assert_equal processed.content, response.body.b
    assert_equal 0, @r2.request_count
  end

  test "?cutout=1 reads the picture from R2 once, caches the derived image by the picture's hash and has its own ETag" do
    canvas = (Vips::Image.black(64, 32, bands: 3) + 255).cast(:uchar).copy(interpretation: :srgb).draw_rect([ 20, 20, 20 ], 20, 8, 24, 16, fill: true)
    item = shop_items(:poster)
    r2_flag_on { item.attach_image(ShipImages::Processor.call(upload_file(canvas.pngsave_buffer), config: ShopItems::Config.current)) }
    item.save!
    get item.image_path
    plain_etag = response.headers["ETag"]
    gets = gets_so_far

    get item.cutout_image_path
    assert_response :success
    assert_equal 4, Vips::Image.webpload_buffer(response.body).bands
    assert_not_equal plain_etag, response.headers["ETag"]
    assert_equal gets + 1, gets_so_far
    derived = response.body

    get item.cutout_image_path
    assert_equal derived, response.body
    assert_equal gets + 1, gets_so_far, "the second cutout came from the cache"
  end

  test "a warm cutout is served even while R2 is down, and a cold one is a 503 that is not cached" do
    item = r2_item(1)
    @r2.fail_all(:get, status: 500)

    get item.cutout_image_path
    assert_response :service_unavailable
    assert_equal "5", response.headers["Retry-After"]
    assert_equal "no-store", response.headers["Cache-Control"]

    @r2.clear_failures
    ImageStore.reset!
    get item.cutout_image_path
    assert_response :success
    @r2.fail_all(:get, status: 500)
    ImageStore.reset!
    get item.cutout_image_path
    assert_response :success
  end

  test "R2 down: a bare 503 with Retry-After, no ETag and no caching, never a 404, and it recovers" do
    item = r2_item(1)
    @r2.fail_all(:get, status: 500)

    get item.image_path

    assert_response :service_unavailable
    assert_equal "5", response.headers["Retry-After"]
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_nil response.headers["ETag"]
    assert_empty response.body

    @r2.clear_failures
    ImageStore.reset!
    get item.image_path
    assert_response :success
  end

  test "a missing object, a timeout and a wrong-sized body are 503s" do
    item = r2_item(1)

    @r2.timeout(:get, times: 2)
    get item.image_path
    assert_response :service_unavailable

    ImageStore.reset!
    @r2.corrupt(:get)
    get item.image_path
    assert_response :service_unavailable

    ImageStore.reset!
    @r2.delete_directly(item.image_storage_key)
    get item.image_path
    assert_response :service_unavailable
  end

  test "an archived item's picture is for staff only and a stranger's request never reaches R2" do
    item = r2_item(1)
    item.update!(active: false)

    get item.image_path
    assert_response :not_found
    assert_equal 0, gets_so_far

    admin!
    get item.image_path
    assert_response :success
    assert_equal 1, gets_so_far
  end

  test "an item without a picture, an unknown key and a bad key are the plain 404 and R2 is never asked" do
    get "/shop/items/tshirt/image"
    assert_response :not_found
    get "/shop/items/nope/image"
    assert_response :not_found
    assert_equal 0, @r2.request_count
  end

  test "the shop catalogue and the landing page never read picture bytes and never show the bucket" do
    item = r2_item(1)
    gets = gets_so_far

    get "/"
    assert_response :success
    assert_not_includes response.body, @r2.url
    assert_not_includes response.body, item.image_storage_key
    assert_equal gets, gets_so_far
  end

  test "ShopItem.image_content_for follows the row: R2 for a keyed item, the bytea for the others, nil without a picture" do
    item = r2_item(1)
    plain = shop_items(:tshirt)

    assert_equal item.image_bytes, ShopItem.image_content_for(item.key)
    assert_nil ShopItem.image_content_for(plain.key)
    assert_nil ShopItem.image_content_for("nope")
  end
end
