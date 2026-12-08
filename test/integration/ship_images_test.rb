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

  PROJECT_FIELDS = { repo_url: REPO, based_on_tutorial: "false" }.freeze

  # What a form that showed the Hack Club notice sends back with it (UnifiedYsws::Consent). Pages without the notice do not have it.
  def consent_token = { UnifiedYsws::Consent::FIELD => UnifiedYsws::Consent.version }

  def ship_form(action: "draft", consent: true, **images)
    { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: action, images: images.values.reduce({}, :merge) }
      .merge(consent ? consent_token : {})
  end

  def create_with(*slots, action: "draft", consent: true)
    post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: action,
                                                 images: slots.reduce({}, :merge) }.merge(consent ? consent_token : {})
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
      assert_select "input[type=file][accept='image/png,image/jpeg,image/webp,image/gif']", 3
      assert_select "input[type=file][name='images[2][file]']"
      assert_select "input[name$='[alt]']", 0
      assert_match(/Add up to 3 screenshots so reviewers can see what you made \(optional\)/, response.body)
      assert_match(/leave out your face, address, passwords and anyone else's personal info/, response.body)
      assert_match(/Only you and the Battletown review team can see these/, response.body)
    end
  end

  test "flag on: a ship still submits without any image" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      ship = create_with(action: "submit")
      assert_redirected_to ship_path(ship)
      assert_equal "submitted", ship.status
      assert_equal 0, ShipImage.count
    end
  end

  test "both flags on (screenshots and the Unified YSWS push): submitting needs a screenshot, a draft does not, and the form says where they go" do
    with_feature(:ship_screenshots) do
      with_feature(:unified_airtable) do
        sign_in_as @user
        get new_project_ship_path(@project)
        assert_match(/Screenshots \(at least one\)/, response.body)
        assert_match(/the first screenshot you add with this note on the page goes to Hack Club with it/, response.body)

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

  test "both flags on: removing the only picture while submitting is refused; with the push flag off nothing is required" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      draft = create_with(pic(1))
      with_feature(:unified_airtable) do
        patch ship_path(draft), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "submit", images: { "1" => { remove: "1" } } }
      end
      assert_equal [ "draft", 1 ], [ draft.reload.status, stored(draft).size ]

      patch ship_path(draft), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "submit", images: { "1" => { remove: "1" } } }
      assert_equal [ "submitted", 0 ], [ draft.reload.status, stored(draft).size ]
    end
  end

  test "the push flag alone asks for nothing: with screenshots off there is no way to add one" do
    with_feature(:unified_airtable) do
      sign_in_as @user
      ship = create_with(action: "submit")
      assert_equal "submitted", ship.status
    end
  end

  # --- consent: which screenshots may go to Hack Club (the Unified YSWS push) ---

  def both_flags(&block) = with_feature(:ship_screenshots) { with_feature(:unified_airtable, &block) }

  test "a picture uploaded under the 'goes to Hack Club' copy is stamped with consent; one uploaded before is not, and a copy keeps its source's" do
    sign_in_as @user
    old = with_feature(:ship_screenshots) { create_with(pic(1)) }
    assert_nil stored(old).sole.hack_club_consent_at, "uploaded under 'Only you and the Battletown review team can see these'"

    both_flags { patch ship_path(old), params: ship_form(action: "draft", two: pic(2)) }
    assert_equal [ false, true ], stored(old).map { |image| image.hack_club_consent_at.present? }

    old.update_columns(status: "rejected", rejection_reason: "Fix it", reviewed_at: Time.current, submitted_at: Time.current)
    both_flags { post project_ships_path(@project, from: old.id), params: ship_form(action: "draft") }
    carried = Ship.order(:id).last
    assert_equal [ false, true ], stored(carried).map { |image| image.hack_club_consent_at.present? }, "carrying a picture is not a new upload"
  end

  test "both flags on: a draft whose only pictures predate the consent cannot be submitted until a new one is added" do
    sign_in_as @user
    draft = with_feature(:ship_screenshots) { create_with(pic(1)) }

    both_flags { patch ship_path(draft), params: ship_form(action: "submit") }
    assert_equal "draft", draft.reload.status
    assert_match(/Add at least one new screenshot before you submit it/, response.body)

    both_flags { patch ship_path(draft), params: ship_form(action: "submit", two: pic(2)) }
    assert_equal "submitted", draft.reload.status
  end

  test "both flags on: the owner can add a screenshot to their ship while it waits for review, into an empty slot only, with consent" do
    ship = ship_with_image
    sign_in_as @user

    both_flags { get ship_path(ship) }
    assert_select "#ship-add-shots-heading", text: "Add a screenshot"
    assert_match(/goes to Hack Club with it, like every You Ship, We Ship project/, css_select("#ship-add-shots-hint").text)
    assert_select "form[action=?] input[type=file][name='images[2][file]']", ship_images_path(ship)

    both_flags { post ship_images_path(ship), params: { images: { "2" => { file: upload_file(png_bytes(40, 12)) } } }.merge(consent_token) }
    assert_redirected_to ship_path(ship)
    assert_equal [ 1, 2 ], stored(ship).map(&:position)
    assert stored(ship).last.hack_club_consent_at
    assert_nil stored(ship).first.hack_club_consent_at, "the old one stays as it was"

    both_flags { post ship_images_path(ship), params: { images: { "1" => { file: upload_file(png_bytes(41, 12)) } } } }
    assert_equal "A ship waiting for review can only get new screenshots in its empty slots.", flash[:alert]
    both_flags { post ship_images_path(ship), params: { images: { "1" => { remove: "1" } } } }
    assert_equal 2, stored(ship).size, "nothing replaced or removed"
  end

  test "adding to a waiting ship: others' ships, drafts, decided ships and the push flag off all get the plain 404" do
    mine = ship_with_image
    sign_in_as @other
    upload = -> { post ship_images_path(mine), params: { images: { "2" => { file: upload_file(png_bytes(40, 12)) } } } }
    both_flags { upload.call }
    assert_response :not_found

    sign_out
    sign_in_as @user
    with_feature(:ship_screenshots) { upload.call }
    assert_response :not_found
    mine.update_columns(status: "rejected", rejection_reason: "x", reviewed_at: Time.current)
    both_flags { upload.call }
    assert_response :not_found
    assert_equal 1, stored(mine).size
  end

  test "both flags on: reviewers see a note on a ship with no screenshot that can be sent to Hack Club" do
    ship = ship_with_image
    make_admin(@other)
    sign_in_as @other

    both_flags { get admin_ship_path(ship) }
    assert_select "#ship-unified-screenshot-note", text: /No screenshot can be sent to Hack Club for this ship/
    with_feature(:ship_screenshots) { get admin_ship_path(ship) }
    assert_select "#ship-unified-screenshot-note", count: 0

    ShipImage.where(ship_id: ship.id).update_all(hack_club_consent_at: Time.current)
    both_flags { get admin_ship_path(ship) }
    assert_select "#ship-unified-screenshot-note", count: 0
  end

  # --- consent is bound to the notice the page showed (round 3) ---

  test "a form rendered before the push was switched on, posted after, carries no notice version: the picture is kept, never shared, and the player is told" do
    sign_in_as @user
    with_feature(:ship_screenshots) { get new_project_ship_path(@project) }
    assert_select "input[name=?]", UnifiedYsws::Consent::FIELD, count: 0
    assert_match(/Only you and the Battletown review team can see these/, response.body)

    ship = both_flags { create_with(pic(1), consent: false) }

    assert_nil stored(ship).sole.hack_club_consent_at
    assert_equal "Draft saved. This screenshot was added before the Hack Club notice, so it will not be shared; add it again to share it.", flash[:notice]
  end

  test "the notice's form carries its version, and only the current version stamps consent: forged, stale or absent ones do not" do
    sign_in_as @user
    both_flags { get new_project_ship_path(@project) }
    assert_select "input[type=hidden][name=?][value=?]", UnifiedYsws::Consent::FIELD, UnifiedYsws::Consent.version

    good = both_flags { create_with(pic(1)) }
    assert stored(good).sole.hack_club_consent_at
    assert_equal "Draft saved.", flash[:notice]

    [ { UnifiedYsws::Consent::FIELD => "999" }, { UnifiedYsws::Consent::FIELD => (UnifiedYsws::Consent.version.to_i - 1).to_s }, {} ].each do |token|
      project = make_project(@user, name: "Other #{token.values.first || 'none'}", hackatime: "other-#{token.values.first || 'none'}")
      code(@user, Date.new(2026, 11, 8), HOUR, hackatime: "other-#{token.values.first || 'none'}")
      both_flags do
        post project_ships_path(project), params: { project: PROJECT_FIELDS, ship: { description: "d" }, ship_action: "draft", images: pic(1) }.merge(token)
      end
      assert_nil stored(Ship.order(:id).last).sole.hack_club_consent_at, token.inspect
    end
  end

  test "the add-a-screenshot route stamps consent only with the notice's version; without it the picture is kept, unshared, and the player is told" do
    ship = ship_with_image
    sign_in_as @user

    both_flags { post ship_images_path(ship), params: { images: { "2" => { file: upload_file(png_bytes(40, 12)) } } } }
    assert_nil stored(ship).last.hack_club_consent_at
    # Slot 3 is still free: the way to share one is a DIFFERENT picture there (the same file would be refused as a duplicate).
    assert_equal "Screenshot added. This screenshot was added before the Hack Club notice, so it will not be shared. To share one, add a different " \
                 "screenshot in a free slot.", flash[:alert]

    both_flags { get ship_path(ship) }
    assert_select "form[action=?] input[type=hidden][name=?][value=?]", ship_images_path(ship), UnifiedYsws::Consent::FIELD, UnifiedYsws::Consent.version
    both_flags { post ship_images_path(ship), params: { images: { "3" => { file: upload_file(png_bytes(41, 12)) } } }.merge(consent_token) }
    assert stored(ship).last.hack_club_consent_at
    assert_equal "Screenshot added.", flash[:notice]
  end

  test "the owner's list marks exactly the picture that goes to Hack Club (the first consented one), and the rest 'Not shared'" do
    ship = ship_with_image # slot 1, before the notice
    both_flags_sign_in_and_add(ship, 3)
    both_flags { get ship_path(ship) }

    assert_select "#ship-shot-1 .ship-shots__sharing", text: "Not shared"
    assert_select "#ship-shot-3 .ship-shots__sharing", text: "Goes to Hack Club if approved"
    assert_equal 3, UnifiedYsws::Consent.chosen(ShipImage.without_content.where(ship_id: ship.id).to_a).position
    assert_match(/the screenshot marked "Goes to Hack Club if approved" goes to Hack Club with it/, css_select(".ship-shots .field__hint").text)
  end

  test "a waiting ship with every slot full and nothing shareable tells the player how to fix it; the reviewer note says the slots are full" do
    ship = ship_with_image
    [ 2, 3 ].each do |position|
      processed = ShipImages::Processor.call(upload_file(png_bytes(30 + position, 20)))
      ShipImage.create!(ship: ship, user: @user, position: position, content: processed.content, width: processed.width, height: processed.height,
                        byte_size: processed.byte_size, sha256: processed.sha256)
    end
    sign_in_as @user
    both_flags { get ship_path(ship) }
    assert_select "#ship-add-shots-full", text: /withdraw this ship .* and submit it again with a new screenshot/m
    assert_select "form[action=?]", ship_images_path(ship), count: 0

    sign_out
    make_admin(@other)
    sign_in_as @other
    both_flags { get admin_ship_path(ship) }
    assert_select "#ship-unified-screenshot-note", text: /All screenshot slots are full/
  end

  test "an approved ship's reviewer note is in the past tense; with both flags off the staff hint is main's own words" do
    ship = ship_with_image
    ship.update_columns(status: "approved", approved_seconds: ship.coded_seconds, reviewed_at: Time.current, reviewer_id: @other.id)
    make_admin(@other)
    sign_in_as @other

    both_flags { get admin_ship_path(ship) }
    assert_select "#ship-unified-screenshot-note", text: /This ship was approved without a screenshot that can be sent to Hack Club/
    assert_no_match(/If you approve it/, css_select("#ship-unified-screenshot-note").text)

    with_feature(:ship_screenshots) { get admin_ship_path(ship) }
    assert_select ".ship-shots .field__hint", text: "Only the teen and staff can see these. Remove one if it shows personal details or anything inappropriate."
    assert_select ".ship-shots__sharing", count: 0
  end

  test "the unshared-upload message fits the ship: a draft adds it again, a waiting ship with a free slot adds a different one, a full one withdraws" do
    sign_in_as @user
    draft = both_flags { create_with(pic(1), consent: false) }
    assert_match(/; add it again to share it\.\z/, flash[:notice])
    assert_equal "This screenshot was added before the Hack Club notice, so it will not be shared; add it again to share it.",
                 UnifiedYsws::Consent.unshared_note(draft)

    waiting = ship_with_image(project: make_project(@user, name: "Waiting one", hackatime: "waiting-one").tap { code(@user, Date.new(2026, 11, 8), HOUR, hackatime: "waiting-one") })
    both_flags { post ship_images_path(waiting), params: { images: { "2" => { file: upload_file(png_bytes(42, 12)) } } } }
    assert_match(/To share one, add a different screenshot in a free slot\.\z/, flash[:alert])

    both_flags { post ship_images_path(waiting), params: { images: { "3" => { file: upload_file(png_bytes(43, 12)) } } } }
    assert_equal 3, stored(waiting).size
    assert_equal "Screenshot added. This screenshot was added before the Hack Club notice, so it will not be shared. All 3 screenshot slots are full: to " \
                 "share one, #{UnifiedYsws::Consent::FULL_SLOTS_WAY_OUT}.", flash[:alert]

    both_flags { get ship_path(waiting) }
    assert_select "#ship-add-shots-full", text: UnifiedYsws::Consent.full_slots_text(3)
    assert_includes css_select("#ship-add-shots-full").text, UnifiedYsws::Consent::FULL_SLOTS_WAY_OUT, "one wording for both"
  end

  def both_flags_sign_in_and_add(ship, position)
    sign_in_as @user
    both_flags { post ship_images_path(ship), params: { images: { position.to_s => { file: upload_file(png_bytes(50 + position, 12)) } } }.merge(consent_token) }
    assert stored(ship).find { |image| image.position == position }.hack_club_consent_at
  end

  test "flag on: uploaded pictures are stored as WebP at their positions and the ship page shows them to the owner" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      ship = create_with(pic(1, jpeg_with_gps_exif(60, 40)), pic(3), action: "submit")
      assert_redirected_to ship_path(ship)
      images = stored(ship)
      assert_equal [ 1, 3 ], images.map(&:position)
      assert(images.all? { |image| image.content.byteslice(8, 4) == "WEBP" && image.user_id == @user.id })
      assert_not_includes images.first.content, "GPS"

      get ship_path(ship)
      assert_select ".ship-shots img", 2
      assert_select ".ship-shots img[src='#{ship_image_path(ship, 1)}'][alt='Screenshot 1 of #{@project.name}']"
      assert_select ".ship-shots img[src='#{ship_image_path(ship, 3)}'][alt='Screenshot 3 of #{@project.name}']"
      assert_select "form[action*=images]", 0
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
      assert_select ".alert--danger li", text: /Screenshot 2: That doesn't look like a PNG, JPEG, WebP or GIF/
      assert_select "textarea", text: /Kept words/
    end
  end

  test "flag on: an oversized-dimension picture and a fourth slot are refused with their own messages" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "draft",
                                                  images: pic(1, png_bytes(6000, 6000)).merge("4" => { file: upload_file(png_bytes) }) }
      assert_response :unprocessable_content
      assert_select ".alert--danger li", text: /Screenshot 1: That picture is too large/
      assert_select ".alert--danger li", text: /You can add up to 3 screenshots/
      assert_equal 0, Ship.count
    end
  end

  test "flag on: a draft's pictures can be replaced and removed, and the edit form shows them" do
    with_feature(:ship_screenshots) do
      sign_in_as @user
      ship = create_with(pic(1), pic(2))
      get edit_ship_path(ship)
      assert_select ".shot-picker__current .shot-picker__preview", 2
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
      rejected.update_columns(status: "rejected", rejection_reason: "More please", reviewed_at: Time.current)
      sign_in_as @user
      get new_project_ship_path(@project, from: rejected.id)
      assert_select "input[type=hidden][name=from][value='#{rejected.id}']"
      assert_select ".shot-picker__preview[src='#{ship_image_path(rejected, 1)}']"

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
      theirs.update_columns(status: "rejected", rejection_reason: "No", reviewed_at: Time.current)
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
      assert_select ".admin-only .ship-shots img[src='#{ship_image_path(ship, 1)}']"
      assert_select "form[action='#{admin_ship_image_path(ship_id: ship.id, position: 1)}'] button", text: /Remove screenshot 1/

      delete admin_ship_image_path(ship_id: ship.id, position: 1)
      assert_redirected_to admin_ship_path(ship)
      assert_equal 0, ShipImage.count
      assert_equal "submitted", ship.reload.status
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

  # --- nothing else embeds a screenshot ---

  test "flag on: the dashboard and the projects list (with its ship history) never embed a screenshot" do
    with_feature(:ship_screenshots) do
      ship_with_image
      sign_in_as @user
      [ dashboard_path, projects_path ].each do |path|
        get path
        assert_response :success
        assert_no_match(%r{/ships/\d+/images/}, response.body, path)
      end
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
end
