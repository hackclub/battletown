require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/ship_images_helper"

# Ship screenshots with the R2 option (flag `r2_storage`): where new pictures go, how they are served from either place, what a failed put does,
# and that every replace, removal and prune queues the object for deletion. Everything talks to the local FakeR2, never the real one.
class R2ShipImagesTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include R2StubHelper

  PROJECT_FIELDS = { repo_url: REPO, based_on_tutorial: "false" }.freeze

  setup do
    OmniAuth.config.test_mode = true
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @original_admins = ENV["ADMIN_HCA_UIDS"]
    Flipper.enable(:ship_screenshots)
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    @other = users(:new_user)
    @other.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    r2_fast_timeouts
  end

  teardown do
    Flipper.disable(:ship_screenshots)
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
    @original_admins.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_admins
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def make_admin(user) = ENV["ADMIN_HCA_UIDS"] = user.hca_uid

  def pic(position, bytes = png_bytes(20 + position, 10), name: "screenshot.png")
    { position.to_s => { file: upload_file(bytes, name: name) } }
  end

  def form(images = {}, action: "draft") = { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: action, images: images }

  def create_with(*slots, action: "draft")
    post project_ships_path(@project), params: form(slots.reduce({}, :merge), action: action)
    Ship.order(:id).last
  end

  def stored(ship) = ShipImage.where(ship_id: ship.id).order(:position).to_a

  def body_text = CGI.unescapeHTML(response.body)

  def pending_keys = R2Deletion.pending.pluck(:object_key)

  # The same answer a stranger gets for any unknown path.
  def assert_plain_not_found = assert_response(:not_found)

  # A ship with one picture kept in R2 (as a flag-on upload would have made it), without going through the form.
  def ship_with_r2_image(status: "submitted", user: @user, project: @project, seed: 1, alt: "Cows")
    ship = submit_ship(project, submit: status != "draft")
    stored = r2_put_picture(:ship, seed)
    ShipImage.create!(ship: ship, user: user, position: 1, content: nil, storage_key: stored.key, storage_content_type: stored.content_type,
                      width: 8 + seed, height: 6, byte_size: stored.byte_size, sha256: stored.sha256, alt: alt)
    ship
  end

  # A ship with one picture in Postgres (the old shape).
  def ship_with_postgres_image(status: "submitted", user: @user, project: @project, seed: 1)
    ship = submit_ship(project, submit: status != "draft")
    bytes = r2_webp(seed)
    ShipImage.create!(ship: ship, user: user, position: 1, content: bytes, width: 8 + seed, height: 6, byte_size: bytes.bytesize,
                      sha256: Digest::SHA256.hexdigest(bytes), alt: "Cows")
    ship
  end

  def drain! = ImageStore::Deletions.drain

  # --- writes: flag off ---

  test "flag off with R2 fully configured: a screenshot goes to Postgres and R2 sees no request at all" do
    sign_in_as @user
    ship = create_with(pic(1))

    image = stored(ship).first
    assert_not_nil image.content
    assert_nil image.storage_key
    assert_equal 0, @r2.request_count
  end

  # --- writes: flag on ---

  test "flag on: a screenshot is put to R2 and the row keeps only the key, size and hash" do
    sign_in_as @user
    r2_flag_on { create_with(pic(1, png_bytes(31, 17), name: "my-secret-name.png")) }

    image = stored(Ship.order(:id).last).first
    assert_nil image.content
    assert_predicate image.storage_key, :present?
    assert_equal "image/webp", image.storage_content_type
    assert ImageStore::Keys.valid?(image.storage_key)
    assert_equal [ image.storage_key ], @r2.keys
    object = @r2.objects.values.first
    assert_equal image.sha256, Digest::SHA256.hexdigest(object[:body])
    assert_equal image.byte_size, object[:body].bytesize
    assert_equal "RIFF", object[:body].byteslice(0, 4)
    assert_equal [ 31, 17 ], [ image.width, image.height ]
  end

  test "flag on: nothing about the person or the file lands in the key, the metadata or the object" do
    sign_in_as @user
    r2_flag_on { create_with(pic(1, png_bytes(31, 17), name: "my-secret-name.png")) }

    ship = Ship.order(:id).last
    everything = @r2.keys.join(" ") + @r2.objects.values.map { |object| object.except(:body).inspect }.join(" ") + @r2.objects.values.first[:body].b
    assert_not_includes everything, "my-secret-name"
    assert_no_match(%r{/(#{ship.id}|#{@user.id})[/.]}, @r2.keys.join(" "))
    assert_match(%r{\Aimages/ship/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\.webp\z}, @r2.keys.first)
  end

  test "flag on for admins only: a staff upload goes to R2 and a teen's stays in Postgres" do
    Flipper.enable_group(:r2_storage, :admins)
    make_admin(@user)
    sign_in_as @user
    staff_ship = create_with(pic(1))
    assert_predicate stored(staff_ship).first.storage_key, :present?

    delete logout_path
    @project = make_project(@other, name: "Teen Project", hackatime: "teen")
    (7..9).each { |day| code(@other, Date.new(2026, 11, day), HOUR, hackatime: "teen") }
    sign_in_as @other
    teen_ship = create_with(pic(2))

    assert_nil stored(teen_ship).first.storage_key
    assert_not_nil stored(teen_ship).first.content
    assert_equal 1, @r2.keys.size
  end

  test "flag on: the puts happen before the ship's transaction opens" do
    sign_in_as @user
    original = ImageStore.method(:put)
    depth = []
    base = ShipImage.connection.open_transactions
    stub_method(ImageStore, :put, ->(**args) { depth << ShipImage.connection.open_transactions; original.call(**args) }) do
      r2_flag_on { create_with(pic(1), pic(2)) }
    end

    assert_equal [ base, base ], depth, "a put inside Ships::Submit's transaction would hold the user and project locks across the network"
  end

  # --- failures: nothing is saved ---

  test "flag on, R2 refusing the put: nothing is saved, the player gets the friendly message and the log has the code" do
    sign_in_as @user
    @r2.fail_all(:put, status: 403)

    log = r2_capture_log do
      assert_no_difference([ "Ship.count", "ShipImage.count" ]) { r2_flag_on { create_with(pic(1)) } }
    end

    assert_response :unprocessable_content
    assert_match(/We couldn't save your screenshots just now, so nothing was saved\. Please try again in a minute\./, body_text)
    assert_no_match(/image storage:/, body_text) # players never see the code
    assert_match(/ImageStore: put failed kind=ship code=forbidden/, log)
    assert_empty @r2.keys
    assert_equal 0, ShipImage.where.not(content: nil).count
  end

  test "flag on, R2 timing out: nothing is saved either" do
    sign_in_as @user
    @r2.timeout(:put, times: 4)

    assert_no_difference([ "Ship.count", "ShipImage.count" ]) { r2_flag_on { create_with(pic(1)) } }
    assert_response :unprocessable_content
    assert_match(/couldn't save your screenshots/, body_text)
  end

  test "flag on, the second of three puts failing: nothing is saved and the first object is released" do
    sign_in_as @user
    original = ImageStore.method(:put)
    calls = 0
    flaky = lambda do |**args|
      calls += 1
      raise ImageStore::Unavailable, :timeout if calls == 2

      original.call(**args)
    end

    assert_no_difference([ "Ship.count", "ShipImage.count" ]) do
      stub_method(ImageStore, :put, flaky) { r2_flag_on { create_with(pic(1), pic(2), pic(3)) } }
    end

    assert_response :unprocessable_content
    assert_equal 1, @r2.keys.size, "the first picture was put before the second failed"
    assert_equal @r2.keys, pending_keys, "and it is queued for deletion"
    drain!
    assert_empty @r2.keys
  end

  test "flag on but R2 not configured: the upload is refused loudly and nothing goes to Postgres" do
    sign_in_as @user
    ENV.delete("R2_BUCKET")
    ImageStore.reset!

    log = r2_capture_log do
      assert_no_difference([ "Ship.count", "ShipImage.count" ]) { r2_flag_on { create_with(pic(1)) } }
    end

    assert_response :unprocessable_content
    assert_match(/couldn't save your screenshots/, body_text)
    assert_match(/not configured code=not_configured/, log)
    assert_equal 0, @r2.request_count
  end

  test "staff see the error code in the message, a teen does not" do
    make_admin(@user)
    sign_in_as @user
    @r2.fail_all(:put, status: 403)

    r2_flag_on { create_with(pic(1)) }

    assert_match(/\(image storage: forbidden\)/, body_text)
  end

  test "a ship that is not saved after the put (a blank description) leaves the object queued for deletion, and the drain removes it" do
    sign_in_as @user
    r2_flag_on do
      post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "" }, ship_action: "submit", images: pic(1) }
    end

    assert_equal 0, ShipImage.count
    assert_equal 1, @r2.keys.size
    assert_equal @r2.keys, pending_keys
    drain!
    assert_empty @r2.keys
  end

  # --- serving ---

  test "the owner gets an R2 picture with the same headers as a Postgres one" do
    ship = ship_with_r2_image(seed: 3)
    sign_in_as @user

    get ship_image_path(ship, 1)

    assert_response :success
    assert_equal r2_webp(3), response.body.b
    assert_equal "image/webp", response.media_type
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_equal "sandbox", response.headers["Content-Security-Policy"]
    assert_equal "inline", response.headers["Content-Disposition"].to_s.split(";").first
    assert_nil response.headers["Location"]
    assert_not_includes response.headers.to_h.values.join(" "), @r2.url
  end

  test "a row with a key is served from R2 even with the flag off, and R2 wins over the retained bytes of a backfilled row" do
    ship = ship_with_r2_image(seed: 4)
    retained = r2_webp(4)
    ShipImage.where(ship_id: ship.id).update_all(content: retained) # the copy a backfill leaves behind (the same size and picture, normally)
    other_bytes = retained.dup.tap { |bytes| bytes.setbyte(bytes.bytesize - 1, bytes.getbyte(bytes.bytesize - 1) ^ 1) }
    @r2.put_directly(ShipImage.find_by!(ship_id: ship.id).storage_key, other_bytes) # so we can tell which copy was served
    sign_in_as @user

    get ship_image_path(ship, 1)

    assert_equal other_bytes, response.body.b
    assert_equal 1, @r2.requests_for(:get).size
  end

  test "a Postgres picture is served as ever and R2 is never asked" do
    ship = ship_with_postgres_image(seed: 5)
    sign_in_as @user

    get ship_image_path(ship, 1)

    assert_equal r2_webp(5), response.body.b
    assert_equal 0, @r2.request_count
  end

  test "the same plain 404 for everyone who may not see it, and R2 is never asked" do
    ship = ship_with_r2_image
    other_project = make_project(@user, name: "Other", hackatime: "other")
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR, hackatime: "other") }
    draft = ship_with_r2_image(status: "draft", project: other_project)

    get ship_image_path(ship, 1) # signed out
    assert_plain_not_found
    sign_in_as @other
    get ship_image_path(ship, 1) # another teen
    assert_plain_not_found
    make_admin(@other)
    get ship_image_path(draft, 1) # staff on someone's draft
    assert_plain_not_found
    get ship_image_path(ship, 2) # no such position
    assert_plain_not_found
    get ship_image_path(0, 1)
    assert_plain_not_found

    assert_equal 0, @r2.requests_for(:get).size, "the objects were put by the setup; nothing may be read"
  end

  test "staff see the pictures of a submitted ship" do
    ship = ship_with_r2_image
    make_admin(@other)
    sign_in_as @other

    get ship_image_path(ship, 1)

    assert_response :success
    assert_equal r2_webp(1), response.body.b
  end

  test "R2 down: the owner gets a bare 503 with Retry-After, never a 404 or another picture, and a stranger still gets the 404" do
    ship = ship_with_r2_image
    sign_in_as @user
    @r2.fail_all(:get, status: 500)

    get ship_image_path(ship, 1)

    assert_response :service_unavailable
    assert_equal "5", response.headers["Retry-After"]
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_nil response.headers["ETag"]
    assert_empty response.body

    @r2.clear_failures
    get ship_image_path(ship, 1)
    assert_response :success

    delete logout_path
    sign_in_as @other
    @r2.fail_all(:get, status: 500)
    get ship_image_path(ship, 1)
    assert_plain_not_found
  end

  test "an object that is missing or has the wrong size is a 503, not a broken picture" do
    ship = ship_with_r2_image
    sign_in_as @user

    @r2.corrupt(:get)
    get ship_image_path(ship, 1)
    assert_response :service_unavailable

    @r2.delete_directly(ShipImage.find_by!(ship_id: ship.id).storage_key)
    get ship_image_path(ship, 1)
    assert_response :service_unavailable
    assert_equal "5", response.headers["Retry-After"]
  end

  test "a timeout from R2 is a 503 as well" do
    ship = ship_with_r2_image
    sign_in_as @user
    @r2.timeout(:get, times: 2)

    get ship_image_path(ship, 1)

    assert_response :service_unavailable
  end

  test "no response reveals the bucket: no public cache, no redirect, no R2 address anywhere" do
    ship = ship_with_r2_image
    sign_in_as @user
    get ship_image_path(ship, 1)
    assert_no_match(/\bpublic\b/, response.headers["Cache-Control"].to_s)
    @r2.fail_all(:get, status: 500)
    get ship_image_path(ship, 1)
    assert_no_match(/\bpublic\b/, response.headers["Cache-Control"].to_s)
    get ship_path(ship)
    assert_not_includes response.body, @r2.url
    assert_not_includes response.body, ImageStore::Slots::SHIP.model.find_by!(ship_id: ship.id).storage_key
  end

  test "listing a ship's pictures never loads the bytes, whichever place they are in" do
    ship = ship_with_r2_image
    sign_in_as @user
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/"ship_images"\."content"/) }
    get ship_path(ship)
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_response :success
    assert_empty statements, statements.inspect
    assert_equal 0, @r2.requests_for(:get).size
  end

  # --- replace, remove, copy ---

  test "replacing a screenshot queues the old object for deletion after the commit and the drain removes only it" do
    sign_in_as @user
    ship = r2_flag_on { create_with(pic(1, png_bytes(21, 10))) }
    old_key = stored(ship).first.storage_key

    assert_difference -> { ImageStore::Deletions.pending_stats[:pending] }, 1 do
      r2_flag_on { patch ship_path(ship), params: form(pic(1, png_bytes(77, 33))) }
    end

    image = stored(ship).first
    assert_not_equal old_key, image.storage_key
    assert_equal [ old_key ], pending_keys
    assert_equal 2, @r2.keys.size, "the old object stays until the drain runs"
    drain!
    assert_equal [ image.storage_key ], @r2.keys
  end

  test "removing a screenshot queues its object" do
    sign_in_as @user
    ship = r2_flag_on { create_with(pic(1), pic(2)) }
    removed = stored(ship).first.storage_key

    patch ship_path(ship), params: form({ "1" => { remove: "1" } })

    assert_equal [ 2 ], stored(ship).map(&:position)
    assert_equal [ removed ], pending_keys
    drain!
    assert_equal 1, @r2.keys.size
  end

  test "replacing an R2 picture while the flag is off writes the bytes to Postgres, clears the key and queues the old object" do
    sign_in_as @user
    ship = r2_flag_on { create_with(pic(1, png_bytes(21, 10))) }
    old_key = stored(ship).first.storage_key

    patch ship_path(ship), params: form(pic(1, png_bytes(60, 30)))

    image = stored(ship).first
    assert_nil image.storage_key
    assert_not_nil image.content
    assert_equal [ old_key ], pending_keys
  end

  test "a replace whose ship save fails keeps the old object and the old row, and queues only the new object" do
    sign_in_as @user
    ship = r2_flag_on { create_with(pic(1, png_bytes(21, 10))) }
    old_key = stored(ship).first.storage_key

    r2_flag_on { patch ship_path(ship), params: { project: PROJECT_FIELDS, ship: { description: "" }, ship_action: "submit", images: pic(1, png_bytes(77, 33)) } }

    assert_equal old_key, stored(ship).first.storage_key
    assert_equal 2, @r2.keys.size
    assert_not_includes pending_keys, old_key
    assert_equal 1, pending_keys.size
    drain!
    assert_equal [ old_key ], @r2.keys
  end

  test "fix and ship again copies pictures into new rows with their own objects, in every combination of where they are" do
    {
      [ :postgres, :postgres ] => false, [ :postgres, :r2 ] => true, [ :r2, :postgres ] => false, [ :r2, :r2 ] => true
    }.each do |(source, destination), flag_on|
      delete logout_path if integration_session.cookies.to_hash.any?
      Ship.where(project: @project).destroy_all
      project = make_project(@user, name: "Copy #{source} #{destination}", hackatime: "copy-#{source}-#{destination}")
      (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR, hackatime: "copy-#{source}-#{destination}") }
      rejected = (source == :r2 ? ship_with_r2_image(project: project, seed: 6) : ship_with_postgres_image(project: project, seed: 6))
      rejected.update_columns(status: "changes_needed", rejection_reason: "More please", reviewed_at: Time.current)
      sign_in_as @user

      fresh = nil
      with_feature(:r2_storage) do
        flag_on || Flipper.disable(:r2_storage)
        post project_ships_path(project), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "draft", from: rejected.id }
        fresh = Ship.order(:id).last
      end

      copy = stored(fresh).first
      original = stored(rejected).first
      assert_equal original.sha256, copy.sha256, "#{source} to #{destination}"
      assert_equal destination == :r2, copy.storage_key.present?, "#{source} to #{destination}"
      assert_equal destination == :postgres, copy.content.present?, "#{source} to #{destination}"
      assert_not_equal original.storage_key, copy.storage_key if copy.storage_key
      assert_equal r2_webp(6), copy.image_bytes

      ImageStore.delete_rows(ShipImage.where(ship_id: rejected.id)) # the old ship's picture goes away ...
      drain!
      assert_equal r2_webp(6), stored(fresh).first.image_bytes, "... and the copy still reads (#{source} to #{destination})"
    end
  end

  test "a copy that cannot be read from R2 (down) saves nothing and says so" do
    rejected = ship_with_r2_image(seed: 6)
    rejected.update_columns(status: "changes_needed", rejection_reason: "More please", reviewed_at: Time.current)
    sign_in_as @user
    @r2.fail_all(:get, status: 500)

    assert_no_difference([ "Ship.count", "ShipImage.count" ]) do
      post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "draft", from: rejected.id }
    end
    assert_response :unprocessable_content
    assert_match(/couldn't save your screenshots/, body_text)
  end

  # --- staff removal and prune ---

  test "staff removing a screenshot hides it from the review copy only; the player's picture and its object stay, and the audit row carries no key" do
    ship = ship_with_r2_image
    key = ShipImage.find_by!(ship_id: ship.id).storage_key
    make_admin(@other)
    sign_in_as @other

    delete admin_ship_image_path(ship_id: ship.id, position: 1)

    assert_equal [ 0, 1 ], [ ship.staff_images.to_a.size, ShipImage.count ]
    assert_empty pending_keys
    event = AdminAuditEvent.where(action: "ship_screenshot_removed").last
    assert_not_includes event.metadata.to_json, key
  end

  test "staff removal in a transaction that fails afterwards keeps the picture and enqueues nothing" do
    ship = ship_with_r2_image
    make_admin(@other)
    sign_in_as @other
    previous = Rails.application.env_config["action_dispatch.show_exceptions"]
    Rails.application.env_config["action_dispatch.show_exceptions"] = :none
    begin
      stub_method(AdminAudit, :record!, ->(**) { raise "audit down" }) do
        assert_raises(RuntimeError) { delete admin_ship_image_path(ship_id: ship.id, position: 1) }
      end
    ensure
      Rails.application.env_config["action_dispatch.show_exceptions"] = previous
    end

    assert_equal 1, ShipImage.count
    assert_empty pending_keys
  end
end
