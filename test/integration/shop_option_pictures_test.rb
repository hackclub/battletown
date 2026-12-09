require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# A choice's own picture (the owner, 2026-12-09: "White" shows the white mouse): staff upload, replace and remove it on the options page, with the
# same re-encode, R2 handling and audit as an item's picture; players get it from its own route only while the choice is offered, and the catalogue
# hands its paths out on each PrizeOption. Only the local FakeR2 is ever contacted.
class ShopOptionPicturesTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include R2StubHelper
  include ShopOptionsHelper

  setup do
    @admin = users(:onboarded)
    @shop = make_options_shop!
    r2_fast_timeouts
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
  end

  teardown { Rails.cache = @original_cache }

  def option_path(key = "red") = "/admin/shop/tshirt/options/groups/colour/options/#{key}"

  def picture(seed = 1) = upload_file(png_bytes(40 + seed, 40, [ seed * 20 % 256, 90, 140 ]), name: "Pat Teen's mouse.png")

  def processed(seed = 1) = ShipImages::Processor.call(picture(seed), config: ShopItems::Config.current)

  def red = ShopOption.find_by!(key: "red")

  def pending_keys = R2Deletion.pending.pluck(:object_key)

  def audit_rows(action) = AdminAuditEvent.where(action: action).order(:id)

  # Red with a picture in Postgres (what an upload makes with the r2_storage flag off).
  def red_with_picture(seed = 1)
    option = red
    option.attach_image(processed(seed))
    option.save!
    option
  end

  def public_path(option = red) = ShopOption.image_path_for("tshirt", "colour", option.key, option.image_sha256)

  # --- staff ---

  test "a picture uploaded with a choice's Save is re-encoded and stored, and the audit says 'picture' and no key or file name" do
    as_admin(@admin)
    patch option_path, params: { shop_option: { image: picture, lock_version: @shop.red.lock_version } }

    assert_redirected_to "/admin/shop/tshirt/options#group-colour"
    option = ShopOption.find(red.id)
    assert_predicate option, :image?
    assert_equal "RIFF", option.image_content.byteslice(0, 4)
    assert_equal option.image_byte_size, option.image_content.bytesize
    row = audit_rows("shop_option_updated").sole
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "colour", "option_key" => "red", "changed" => "picture" }, row.metadata)
    assert_no_match(/Pat|mouse|images\//, row.metadata.to_json)
    get "/admin/shop/tshirt/options"
    assert_select "tr#option-colour-red img.admin-options__thumb[src='#{public_path(option)}'][alt='']"
    assert_select "tr#option-colour-red input[type=checkbox][name='shop_option[remove_image]'][form=option-colour-red-form]"
    assert_select "form#option-colour-red-form[enctype='multipart/form-data']"
  end

  test "with the r2_storage flag on the picture is put to R2 before the transaction, replacing it queues the old object, removing it queues the last" do
    as_admin(@admin)
    base = ShopOption.connection.open_transactions
    depth = []
    original = ImageStore.method(:put)
    stub_method(ImageStore, :put, ->(**args) { depth << ShopOption.connection.open_transactions; original.call(**args) }) do
      r2_flag_on { patch option_path, params: { shop_option: { image: picture(1), lock_version: red.lock_version } } }
    end
    assert_equal [ base ], depth
    first = ShopOption.find(red.id)
    assert_nil first.image_content
    assert ImageStore::Keys.valid?(first.image_storage_key)
    assert_equal [ first.image_storage_key ], @r2.keys

    r2_flag_on { patch option_path, params: { shop_option: { image: picture(2), lock_version: first.lock_version } } }
    second = ShopOption.find(red.id)
    assert_not_equal first.image_storage_key, second.image_storage_key
    assert_equal [ first.image_storage_key ], pending_keys

    patch option_path, params: { shop_option: { remove_image: "1", lock_version: second.lock_version } }
    gone = ShopOption.find(red.id)
    assert_not_predicate gone, :image?
    assert_nil gone.image_storage_key
    assert_equal [ first.image_storage_key, second.image_storage_key ].sort, pending_keys.sort
    assert_equal [ "picture" ] * 3, audit_rows("shop_option_updated").map { |row| row.metadata["changed"] }
    ImageStore::Deletions.drain
    assert_empty @r2.keys
  end

  test "a new choice can come with its picture, and the created row says so" do
    as_admin(@admin)
    post "/admin/shop/tshirt/options/groups/colour/options", params: { shop_option: { key: "white", label: "White", image: picture } }

    assert_predicate ShopOption.find_by!(key: "white"), :image?
    assert_equal true, audit_rows("shop_option_created").sole.metadata["picture"]
  end

  test "a file that is not a picture is refused with the reason, and nothing changes; R2 refusing the put saves nothing either" do
    as_admin(@admin)
    patch option_path, params: { shop_option: { label: "Crimson", image: upload_file("not a picture", name: "x.png"), lock_version: red.lock_version } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /The picture:/
    assert_equal "Red", red.label
    assert_not_predicate red, :image?

    @r2.fail_all(:put, status: 403)
    r2_flag_on { patch option_path, params: { shop_option: { label: "Crimson", image: picture, lock_version: red.lock_version } } }
    assert_response :unprocessable_content
    assert_equal "Red", red.label
    assert_empty @r2.keys
    assert_empty pending_keys
    assert_equal 0, audit_rows("shop_option_updated").count
  end

  test "Remove on a choice with no picture changes nothing, and an edit that changes no picture leaves it alone" do
    as_admin(@admin)
    patch option_path, params: { shop_option: { remove_image: "1", lock_version: red.lock_version } }
    assert_match(/Nothing to change/, flash[:notice])
    option = red_with_picture
    patch option_path, params: { shop_option: { label: "Crimson", lock_version: option.lock_version } }
    assert_equal option.image_sha256, red.image_sha256
    assert_equal "label", audit_rows("shop_option_updated").sole.metadata["changed"]
  end

  test "deleting an unused group or choice with a picture in R2 queues its object" do
    as_admin(@admin)
    r2_flag_on { patch option_path, params: { shop_option: { image: picture, lock_version: red.lock_version } } }
    key = red.image_storage_key
    delete option_path
    assert_nil ShopOption.find_by(key: "red")
    assert_equal [ key ], pending_keys
  end

  # --- players ---

  test "the catalogue hands each choice its picture and cutout paths, and nil for one with none" do
    option = red_with_picture
    with_feature(:shop_options) do
      red_value, black_value = Prize.find("tshirt").option_groups.first.options.values_at(1, 0)
      assert_equal public_path(option), red_value.image
      assert_equal ShopOption.image_path_for("tshirt", "colour", "red", option.image_sha256, cutout: true), red_value.cutout_image
      assert_includes red_value.cutout_image, "cutout=1"
      assert_match(%r{\A/shop/items/tshirt/options/colour/red/image\?v=\h{12}\z}, red_value.image)
      assert_nil black_value.image
      assert_not black_value.image?
    end
  end

  test "players get the picture while the choice is offered: a WebP with the item picture's headers, an ETag, a 304 and a cutout" do
    canvas = (Vips::Image.black(64, 32, bands: 3) + 255).cast(:uchar).copy(interpretation: :srgb).draw_rect([ 20, 20, 20 ], 20, 8, 24, 16, fill: true)
    option = red
    option.attach_image(ShipImages::Processor.call(upload_file(canvas.pngsave_buffer), config: ShopItems::Config.current))
    option.save!
    with_feature(:shop_options) do
      get public_path(option)
      assert_response :success
      assert_equal "image/webp", response.media_type
      assert_equal option.image_content, response.body.b
      assert_equal "nosniff", response.headers["X-Content-Type-Options"]
      assert_equal "sandbox", response.headers["Content-Security-Policy"]
      assert_includes response.headers["Cache-Control"], "private"
      etag = response.headers["ETag"]
      get public_path(option), headers: { "If-None-Match" => etag }
      assert_response :not_modified
      get ShopOption.image_path_for("tshirt", "colour", "red", option.image_sha256, cutout: true)
      assert_response :success
      assert_equal 4, Vips::Image.webpload_buffer(response.body).bands
      assert_not_equal etag, response.headers["ETag"]
    end
  end

  test "with the flag off, or the item, group or choice archived, the picture is a plain 404 for players and served to staff" do
    option = red_with_picture
    path = public_path(option)
    get path
    assert_response :not_found, "flag off"
    with_feature(:shop_options) do
      get path
      assert_response :success, "offered"
      [ @shop.item, @shop.colour, option ].each do |record|
        record.reload.update!(active: false)
        get path
        assert_response :not_found, "#{record.class.name} archived"
        record.reload.update!(active: true)
      end
      as_admin(@admin)
      get path
      assert_response :success
    end
    sign_in_as users(:new_user)
    get path
    assert_response :not_found, "a signed-in player who is not staff sees nothing either"
  end

  test "a choice with no picture, unknown keys and badly formed keys are a plain 404" do
    with_feature(:shop_options) do
      [ "/shop/items/tshirt/options/colour/black/image", "/shop/items/tshirt/options/colour/nope/image", "/shop/items/tshirt/options/nope/red/image",
        "/shop/items/nope/options/colour/red/image", "/shop/items/tshirt/options/Colour/red/image", "/shop/items/tshirt/options/colour/red/image.png" ].each do |path|
        get path
        assert_response :not_found, path
      end
    end
  end

  test "a choice whose picture lives in R2 is read from R2, and R2 being down is a 503 with Retry-After" do
    option = red
    r2_flag_on { option.attach_image(processed) }
    option.save!
    with_feature(:shop_options) do
      get public_path(option)
      assert_response :success
      assert_equal @r2.objects.values.first[:body], response.body.b
      @r2.fail_all(:get, status: 500)
      get ShopOption.image_path_for("tshirt", "colour", "red", option.image_sha256, cutout: true) # nothing cached yet: the cutout needs the bytes
      assert_response :service_unavailable
      assert_equal "5", response.headers["Retry-After"]
    end
  end
end
