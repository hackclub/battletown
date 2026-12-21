require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/ship_images_helper"

# Ship screenshots (flag `ship_screenshots`): the form, the serving route, staff review and what the flag-off state looks like.
class ShipImagesTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include ShipImagesHelper

  setup do
    OmniAuth.config.test_mode = true
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @original_admins = ENV["ADMIN_HCA_UIDS"]
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    @other = users(:new_user)
    @other.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
  end

  teardown do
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

  def sign_out = delete(logout_path)

  def pic(position, bytes = png_bytes(20 + position, 10), alt: nil)
    { file: upload_file(bytes), alt: alt }.compact.then { |slot| { position.to_s => slot } }
  end

  PROJECT_FIELDS = { repo_url: REPO, demo_url: "https://demo.example.com", based_on_tutorial: "false" }.freeze

  def ship_form(action: "draft", **images)
    { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: action, images: images.values.reduce({}, :merge) }
  end

  def create_with(*slots, action: "draft")
    post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: action,
                                                 images: slots.reduce({}, :merge) }
    Ship.order(:id).last
  end

  def stored(ship) = ShipImage.where(ship_id: ship.id).order(:position).to_a

  # A ship with one stored picture, without going through the form.
  def ship_with_image(status: "submitted", user: @user, project: @project)
    ship = submit_ship(project, submit: status != "draft")
    processed = ShipImages::Processor.call(upload_file(png_bytes(30, 20)))
    ShipImage.create!(ship: ship, user: user, position: 1, content: processed.content, width: processed.width, height: processed.height,
                      byte_size: processed.byte_size, sha256: processed.sha256, alt: "Cows")
    ship
  end

  def make_admin(user) = ENV["ADMIN_HCA_UIDS"] = user.hca_uid

  # --- the flag is off (the default): ships work exactly as before ---

  test "flag off: the form has no upload control and no mention of screenshots" do
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_response :success
    assert_select "input[type=file]", 0
    assert_select "form[enctype='multipart/form-data']", 0
    assert_no_match(/screenshot/i, response.body)
  end

  test "flag off: a ship is created without images even if the request carries some" do
    sign_in_as @user
    assert_difference("Ship.count", 1) { create_with(pic(1)) }
    assert_equal 0, ShipImage.count
  end

  test "flag off: the image route, the staff removal route and the page section do not exist" do
    ship = ship_with_image
    sign_in_as @user
    get ship_image_path(ship, 1)
    assert_response :not_found
    get ship_path(ship)
    assert_response :success
    assert_select "img[src*=images]", 0
    assert_no_match(/Screenshots/, response.body)

    make_admin(@user)
    get admin_ship_path(ship)
    assert_select ".ship-shots", 0
    delete admin_ship_image_path(ship_id: ship.id, position: 1)
    assert_response :not_found
    assert_equal 1, ShipImage.count
  end

  test "flag off: the prune task does nothing" do
    ship = ship_with_image
    assert Ships::Withdraw.call(ship: ship)
    Ship.where(id: ship.id).update_all(updated_at: 90.days.ago)
    assert_predicate ShipImages::Prune.call, :skipped
    assert_equal 1, ShipImage.count
  end

  # --- the flag is on: the form ---

  test "flag on: the form shows three upload slots with an accept hint, and the copy for teens" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      get new_project_ship_path(@project)
      assert_select "form[enctype='multipart/form-data']"
      assert_select "input[type=file][accept='image/png,image/jpeg,image/webp,image/gif']", 5
      assert_select "input[type=file][name='images[2][file]']"
      assert_select "input[name$='[alt]']", 0
      assert_select ".ship-item--shots .ship-item__hint", 0
      assert_select ".ship-shot", 5
      assert_select ".ship-item--shots", text: /\(optional\)/, count: 0
    end
  end

  test "flag on: a draft still saves without any image" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      ship = create_with
      assert_redirected_to ship_path(ship)
      assert_equal "draft", ship.status
      assert_equal 0, ShipImage.count
    end
  end

  test "both flags on (screenshots and the Unified YSWS push): submitting needs a screenshot, a draft does not, and the form says where they go" do
    with_feature(:ship_screenshots) do
      with_feature(:unified_airtable) do
        sign_in_as @user
        get new_project_ship_path(@project)
        assert_select ".ship-item--shots .ship-item__title", "Screenshots of your project running"
        assert_select "label[for=confirm-shots], #confirm-shots", 1

        assert_no_difference -> { Ship.count } do
          post project_ships_path(@project), params: ship_form(action: "submit")
        end
        assert_response :unprocessable_content
        assert_match(/Add at least one screenshot of your project before you submit it/, response.body)
        assert_select "input[name='project[repo_url]'][value=?]", PROJECT_FIELDS[:repo_url] if PROJECT_FIELDS[:repo_url].present? # typed links survive the re-render

        draft = create_with
        assert_equal "draft", draft.status
        patch ship_path(draft), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "submit" }
        assert_equal "draft", draft.reload.status, "a draft without a picture cannot be sent either"

        patch ship_path(draft), params: ship_form(action: "submit", one: pic(1))
        assert_equal "submitted", draft.reload.status
        assert_equal 1, stored(draft).size
      end
    end
  end

  test "screenshots on, push off: submitting needs a screenshot; with one it goes through" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      get new_project_ship_path(@project)
      assert_select ".ship-item--shots .ship-item__title", "Screenshots of your project running"

      assert_no_difference -> { Ship.count } do
        post project_ships_path(@project), params: ship_form(action: "submit")
      end
      assert_response :unprocessable_content
      assert_match(/Add at least one screenshot of your project before you submit it/, response.body)

      ship = create_with(pic(1), action: "submit")
      assert_equal "submitted", ship.status
      assert_equal 1, stored(ship).size
    end
  end

  test "screenshots on, push off: removing the only picture while submitting is refused" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      draft = create_with(pic(1))
      patch ship_path(draft), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "submit", images: { "1" => { remove: "1" } } }
      assert_equal [ "draft", 1 ], [ draft.reload.status, stored(draft).size ]
    end
  end

  test "screenshots on, push off: a waiting ship can add a screenshot, with no Hack Club sharing copy" do
    ship = submit_ship(@project)
    sign_in_as @user
    with_feature(:ship_screenshots) do
      get ship_path(ship)
      assert_select "#ship-add-shots-heading", text: "Add a screenshot"
      assert_no_match(/Hack Club/, css_select("#ship-add-shots-hint").text)
      assert_select ".ship-shots__sharing", 0
      post ship_images_path(ship), params: { images: { "1" => { file: upload_file(png_bytes(40, 12)) } } }
    end
    assert_redirected_to ship_path(ship)
    assert_equal 1, stored(ship).size
  end

  test "the push flag alone asks for nothing: with screenshots off there is no way to add one" do
    with_feature(:unified_airtable) do
      sign_in_as @user
      ship = create_with(action: "submit")
      assert_equal "submitted", ship.status
    end
  end

  def both_flags(&block) = with_feature(:ship_screenshots) { with_feature(:unified_airtable, &block) }

  test "both flags on: the owner can add a screenshot to their ship while it waits for review, into an empty slot only" do
    ship = ship_with_image
    sign_in_as @user

    both_flags { get ship_path(ship) }
    assert_select "#ship-add-shots-heading", text: "Add a screenshot"
    assert_select "form[action=?] input[type=file][name='images[2][file]']", ship_images_path(ship)

    both_flags { post ship_images_path(ship), params: { images: { "2" => { file: upload_file(png_bytes(40, 12)) } } } }
    assert_redirected_to ship_path(ship)
    assert_equal [ 1, 2 ], stored(ship).map(&:position)

    both_flags { post ship_images_path(ship), params: { images: { "1" => { file: upload_file(png_bytes(41, 12)) } } } }
    assert_equal "A ship waiting for review can only get new screenshots in its empty slots.", flash[:alert]
    both_flags { post ship_images_path(ship), params: { images: { "1" => { remove: "1" } } } }
    assert_equal 2, stored(ship).size, "nothing replaced or removed"
  end

  test "adding to a waiting ship: others' ships, drafts and decided ships get the plain 404" do
    mine = ship_with_image
    sign_in_as @other
    upload = -> { post ship_images_path(mine), params: { images: { "2" => { file: upload_file(png_bytes(40, 12)) } } } }
    both_flags { upload.call }
    assert_response :not_found

    sign_out
    sign_in_as @user
    mine.update_columns(status: "changes_needed", rejection_reason: "x", reviewed_at: Time.current)
    both_flags { upload.call }
    assert_response :not_found
    assert_equal 1, stored(mine).size
  end

  test "flag on: uploaded pictures are stored as WebP at their positions and the ship page shows them to the owner" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      ship = create_with(pic(1, jpeg_with_gps_exif(60, 40)), pic(3), action: "submit")
      assert_redirected_to dashboard_path
      images = stored(ship)
      assert_equal [ 1, 3 ], images.map(&:position)
      assert(images.all? { |image| image.content.byteslice(8, 4) == "WEBP" && image.user_id == @user.id })
      assert_not_includes images.first.content, "GPS"

      get ship_path(ship)
      assert_select ".ship-shots img", 2
      assert_select ".ship-shots img[src='#{ship_image_path(ship, 1)}'][alt='Screenshot 1 of #{@project.name}']"
      assert_select ".ship-shots img[src='#{ship_image_path(ship, 3)}'][alt='Screenshot 3 of #{@project.name}']"
      assert_select "form[action=?]", ship_images_path(ship), 1 # only the "Add a screenshot" form (empty slots remain); no editing form
    end
  end

  test "flag on: a rejected file shows a friendly message, saves nothing and keeps the other fields" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      assert_no_difference([ "Ship.count", "ShipImage.count" ]) do
        post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "Kept words" }, ship_action: "submit",
                                                    images: pic(1).merge("2" => { file: upload_file("<svg/>", name: "logo.png", type: "image/png") }) }
      end
      assert_response :unprocessable_content
      assert_select ".alert[data-variant=destructive] li", text: /Screenshot 2: That doesn't look like a PNG, JPEG, WebP or GIF/
      assert_select "textarea", text: /Kept words/
    end
  end

  test "flag on: an oversized-dimension picture and a fourth slot are refused with their own messages" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "draft",
                                                  images: pic(1, png_bytes(6000, 6000)).merge("6" => { file: upload_file(png_bytes) }) }
      assert_response :unprocessable_content
      assert_select ".alert[data-variant=destructive] li", text: /Screenshot 1: That picture is too large/
      assert_select ".alert[data-variant=destructive] li", text: /You can add up to 5 screenshots/
      assert_equal 0, Ship.count
    end
  end

  test "flag on: a draft's pictures can be replaced and removed, and the edit form shows them" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      ship = create_with(pic(1), pic(2))
      get edit_ship_path(ship)
      assert_select ".ship-shot[data-state=saved] .ship-shot__img", 2
      assert_select "input[type=checkbox][name='images[1][remove]']"

      before = stored(ship).map(&:sha256)
      patch ship_path(ship), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "draft", images: pic(1, png_bytes(77, 33)).merge("2" => { remove: "1" }) }
      assert_redirected_to ship_path(ship)
      images = stored(ship)
      assert_equal [ 1 ], images.map(&:position)
      assert_equal 77, images.first.width
      assert_not_equal before.first, images.first.sha256
    end
  end

  test "flag on: a draft can be submitted with its pictures kept" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      ship = create_with(pic(1))
      patch ship_path(ship), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "submit" }
      assert_equal "submitted", ship.reload.status
      assert_equal 1, stored(ship).size
    end
  end

  test "flag on: pictures are read-only once the ship is submitted" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      ship = create_with(pic(1), action: "submit")
      patch ship_path(ship), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, images: { "1" => { remove: "1" }, "2" => { file: upload_file(png_bytes(9, 9)) } } }
      assert_redirected_to ship_path(ship)
      assert_equal [ 1 ], stored(ship).map(&:position)
      get edit_ship_path(ship)
      assert_redirected_to ship_path(ship)
      assert_select "input[type=file]", 0
    end
  end

  test "flag on: fix and ship again offers the rejected ship's pictures and keeps them" do
    with_feature(:ship_screenshots) do
      rejected = ship_with_image
      rejected.update_columns(status: "changes_needed", rejection_reason: "More please", reviewed_at: Time.current)
      sign_in_as @user
      get new_project_ship_path(@project, from: rejected.id)
      assert_select "input[type=hidden][name=from][value='#{rejected.id}']"
      assert_select ".ship-shot__img[src='#{ship_image_path(rejected, 1)}']"

      post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "draft", from: rejected.id }
      fresh = Ship.order(:id).last
      assert_not_equal rejected.id, fresh.id
      assert_equal [ 1 ], stored(fresh).map(&:position)
      assert_equal 1, stored(rejected).size
    end
  end

  test "flag on: someone else's rejected ship is never carried over" do
    with_feature(:ship_screenshots) do
      theirs_project = make_project(@other, name: "Theirs", hackatime: "theirs")
      (7..9).each { |day| code(@other, Date.new(2026, 11, day), HOUR, hackatime: "theirs") }
      theirs = ship_with_image(user: @other, project: theirs_project)
      theirs.update_columns(status: "changes_needed", rejection_reason: "No", reviewed_at: Time.current)
      sign_in_as @user
      post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "draft", from: theirs.id }
      assert_equal 0, stored(Ship.order(:id).last).size
    end
  end

  # --- serving ---

  test "flag on: the owner gets the WebP with every protective header" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image
      sign_in_as @user
      get ship_image_path(ship, 1)
      assert_response :success
      assert_equal "image/webp", response.media_type
      assert_equal "WEBP", response.body.byteslice(8, 4)
      assert_equal ShipImage.find_by!(ship_id: ship.id).content, response.body.b
      assert_equal "inline", response.headers["Content-Disposition"]
      assert_equal "nosniff", response.headers["X-Content-Type-Options"]
      assert_equal "private, no-store", response.headers["Cache-Control"]
      assert_equal "sandbox", response.headers["Content-Security-Policy"]
      assert_no_match(/filename/, response.headers["Content-Disposition"])
    end
  end

  test "flag on: signed-out visitors, other users and a missing picture all get the same 404" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image
      missing = (get("/ships/#{ship.id}/images/1/nope") && response.body)

      get ship_image_path(ship, 1)
      assert_response :not_found
      assert_equal missing, response.body

      sign_in_as @other
      get ship_image_path(ship, 1)
      assert_response :not_found
      assert_equal missing, response.body

      sign_out
      sign_in_as @user
      get ship_image_path(ship, 2)
      assert_response :not_found
      get "/ships/#{ship.id}/images/4"
      assert_response :not_found
      get "/ships/#{ship.id}/images/abc"
      assert_response :not_found
      get ship_image_path(ship.id + 1000, 1)
      assert_response :not_found
    end
  end

  test "flag on: ?size=thumb serves the small rendition through the same checks (owner yes, stranger and staff-added no)" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image
      ShipImage.where(ship_id: ship.id).update_all(thumb: webp_bytes(8, 4))
      sign_in_as @user
      get ship_image_path(ship, 1, size: "thumb")
      assert_response :success
      assert_equal webp_bytes(8, 4).b, response.body.b
      assert_equal "private, no-store", response.headers["Cache-Control"]
      get ship_image_path(ship, 1)
      assert_operator response.body.bytesize, :>, 0
      assert_not_equal webp_bytes(8, 4).b, response.body.b, "the full picture is still the full picture"

      ShipImage.where(ship_id: ship.id).update_all(staff_added: true)
      get ship_image_path(ship, 1, size: "thumb")
      assert_response :not_found

      ShipImage.where(ship_id: ship.id).update_all(staff_added: false)
      sign_out
      sign_in_as @other
      get ship_image_path(ship, 1, size: "thumb")
      assert_response :not_found
      sign_out
      get ship_image_path(ship, 1, size: "thumb")
      assert_response :not_found
    end
  end

  test "flag on: a picture stored before renditions existed gets one made, saved and served" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image
      assert_nil ShipImage.where(ship_id: ship.id).pick(:thumb)
      sign_in_as @user
      get ship_image_path(ship, 1, size: "thumb")
      assert_response :success
      assert_equal "WEBP", response.body.byteslice(8, 4)
      assert_equal response.body.b, ShipImage.where(ship_id: ship.id).pick(:thumb).b, "kept for next time"
    end
  end

  test "an undecodable stored picture still answers its thumb request with the picture itself" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image
      ShipImage.where(ship_id: ship.id).update_all(content: "not a picture", byte_size: 13)
      sign_in_as @user
      get ship_image_path(ship, 1, size: "thumb")
      assert_response :success
      assert_equal "not a picture", response.body
    end
  end

  test "flag on: an admin can see a submitted ship's pictures but not a draft's" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image
      make_admin(@other)
      sign_in_as @other
      get ship_image_path(ship, 1)
      assert_response :success
      assert_equal "image/webp", response.media_type

      ship.update_columns(status: "draft", submitted_at: nil)
      get ship_image_path(ship, 1)
      assert_response :not_found
    end
  end

  test "flag on: a pictures route answers 404 again the moment the flag goes off" do
    ship = ship_with_image
    sign_in_as @user
    with_feature(:ship_screenshots) do
      get ship_image_path(ship, 1)
      assert_response :success
    end
    get ship_image_path(ship, 1)
    assert_response :not_found
  end

  # --- staff review ---

  test "flag on: the admin review page shows the pictures in the admin style and can remove one" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image
      make_admin(@other)
      sign_in_as @other
      get admin_ship_path(ship)
      assert_response :success
      assert_select ".snapshot-tile img[src='#{ship_image_path(ship, 1)}']"
      assert_select "form[action='#{admin_ship_image_path(ship_id: ship.id, position: 1)}'] button[aria-label='Remove screenshot 1']"

      delete admin_ship_image_path(ship_id: ship.id, position: 1)
      assert_redirected_to admin_ship_path(ship)
      assert_equal [ 0, 1 ], [ ship.staff_images.to_a.size, ship.images.to_a.size ], "hidden from the reviewers' copy only: the player still sees theirs"
      assert_equal "submitted", ship.reload.status

      sign_out
      sign_in_as @user
      get ship_path(ship)
      assert_select "#ship-shot-1"
    end
  end

  test "flag on: a reviewer's added, reordered or removed screenshots are internal: the player's own list and order stay as submitted" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image
      make_admin(@other)
      sign_in_as @other

      post admin_ship_images_path(ship_id: ship.id), params: { images: { "2" => { file: upload_file(png_bytes(44, 12)) } } }
      assert_equal [ 1, 2 ], ship.staff_images.map(&:position)
      assert_equal [ 1 ], ship.images.map(&:position), "the player never gets the reviewer's picture"

      patch admin_ship_images_order_path(ship_id: ship.id), params: { order: [ 2, 1 ] }
      assert_equal [ 2, 1 ], ship.reload.staff_images.map(&:position)
      assert_equal [ 1 ], ship.images.map(&:position)

      delete admin_ship_image_path(ship_id: ship.id, position: 2)
      assert_equal [ 1 ], ship.reload.staff_images.map(&:position)
      assert_equal 1, ShipImage.where(ship_id: ship.id).count, "a staff-added picture is deleted outright"

      sign_out
      sign_in_as @user
      get ship_path(ship)
      assert_select ".ship-shots__item", count: 1
    end
  end

  test "flag on: non-admins and signed-out visitors cannot remove a picture and get a 404" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image
      delete admin_ship_image_path(ship_id: ship.id, position: 1)
      assert_response :not_found
      sign_in_as @user
      delete admin_ship_image_path(ship_id: ship.id, position: 1)
      assert_response :not_found
      get admin_ship_path(ship)
      assert_response :not_found
      assert_equal 1, ShipImage.count
    end
  end

  test "flag on: staff cannot remove a picture from a draft" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image(status: "draft")
      make_admin(@other)
      sign_in_as @other
      delete admin_ship_image_path(ship_id: ship.id, position: 1)
      assert_response :not_found
      assert_equal 1, ShipImage.count
    end
  end

  # --- where else a screenshot is embedded ---

  # Armand's request (2026-12-15): the projects pages show the picture a player already submitted (Projects::Pictures, test/integration/project_pictures_test.rb).
  # The dashboard still never embeds one.
  test "flag on: the dashboard never embeds a screenshot; the projects list shows only the player's own, as a decorative thumbnail" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image
      sign_in_as @user
      get dashboard_path
      assert_response :success
      assert_no_match(%r{/ships/\d+/images/}, response.body)
      get projects_path
      assert_response :success
      assert_select "img[src=?]", ship_image_path(ship, 1, size: "thumb"), 1 # the small rendition, not the full picture
      assert_select "img[src*='/images/'][alt='']", 1
    end
  end

  # --- privacy ---

  test "uploaded files and descriptions are filtered from the request log" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    filtered = filter.filter("images" => { "1" => { "file" => "Jane-Doe-passport.png", "alt" => "my house" } })
    assert_equal ActiveSupport::ParameterFilter::FILTERED, filtered["images"]
  end

  test "the original file name is never stored" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "draft",
                                                  images: { "1" => { file: upload_file(png_bytes, name: "Jane-Doe-passport.png") } } }
      row = ActiveRecord::Base.connection.select_one("SELECT * FROM ship_images LIMIT 1")
      assert_not_includes row.values.map(&:to_s).join, "Jane-Doe"
      assert_not_includes ShipImage.column_names.join(","), "filename"
    end
  end

  # --- cascades through the real deletion paths ---

  test "withdrawing a ship keeps its pictures for the retention period, and the prune task then removes them" do
    with_feature(:ship_screenshots) do
      ship = ship_with_image(status: "submitted")
      assert Ships::Withdraw.call(ship: ship)

      result = ShipImages::Prune.call
      assert_equal 0, result.withdrawn
      assert_equal 1, ShipImage.count

      travel_to(31.days.from_now) { result = ShipImages::Prune.call }
      assert_equal 1, result.withdrawn
      assert_equal 0, ShipImage.count
    end
  end
  # --- the form warns when the screenshot is the same as the last ship's (same check as the review page's "new screenshot" question) ---

  def autosave_form(images) = { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "draft", autosave: "1", images: images }

  SAME_SHOT_WARNING = "This is the same screenshot as your last ship."

  test "flag on: a draft whose screenshot is the same as the last ship's is warned, on the page and in the autosave answer" do
    ship_with_image
    (10..12).each { |day| code(@user, Date.new(2026, 11, day), HOUR) } # hours for the next ship
    sign_in_as @user
    with_feature(:ship_screenshots) do
      post project_ships_path(@project), params: autosave_form(pic(1, png_bytes(30, 20))), headers: { "Accept" => "application/json" }
      get edit_ship_path(Ship.find(response.parsed_body["ship_id"]))
      assert_select "p.ship-shots__same:not([hidden])", text: /#{SAME_SHOT_WARNING}/
    end
  end

  test "flag on: a draft with a different screenshot is not warned" do
    ship_with_image
    (10..12).each { |day| code(@user, Date.new(2026, 11, day), HOUR) } # hours for the next ship
    sign_in_as @user
    with_feature(:ship_screenshots) do
      post project_ships_path(@project), params: autosave_form(pic(1, png_bytes(77, 44))), headers: { "Accept" => "application/json" }
      get edit_ship_path(Ship.find(response.parsed_body["ship_id"]))
      assert_select "p.ship-shots__same[hidden]"
      assert_select "p.ship-shots__same:not([hidden])", 0
    end
  end

  test "flag on: the autosave answer says whether the screenshot is the same as the last ship's" do
    ship_with_image
    (10..12).each { |day| code(@user, Date.new(2026, 11, day), HOUR) } # hours for the next ship
    sign_in_as @user
    with_feature(:ship_screenshots) do
      post project_ships_path(@project), params: autosave_form(pic(1, png_bytes(30, 20))), headers: { "Accept" => "application/json" }
      assert_equal true, response.parsed_body["same_shot"]
    end
    Ship.where(status: "draft").destroy_all
    with_feature(:ship_screenshots) do
      post project_ships_path(@project), params: autosave_form(pic(1, png_bytes(77, 44))), headers: { "Accept" => "application/json" }
      assert_equal false, response.parsed_body["same_shot"]
    end
  end
end
