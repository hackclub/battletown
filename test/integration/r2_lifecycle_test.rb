require "test_helper"
require_relative "../support/r2_rows_helper"
require_relative "../support/privacy_helper"
require_relative "../support/token_revocation_double"

# The whole life of stored pictures, end to end, against the local stand-in for R2: a teen's screenshot and Slack picture and a staff-made shop and boss
# picture are uploaded with the flag on; a Postgres-only picture is backfilled; everything is read back THROUGH THE APP (the bucket is private: no
# redirect, no URL to R2); the teen is deleted through the privacy API; the drain empties the bucket of everything that was theirs and nothing else.
class R2LifecycleTest < ActionDispatch::IntegrationTest
  include R2RowsHelper
  include PrivacyHelper
  include TokenRevocationDouble

  setup do
    OmniAuth.config.test_mode = true
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    Flipper.enable(:ship_screenshots)
    @teen = users(:onboarded)
    @teen.update_columns(email: "teen-r2@example.test")
    @viewer = users(:new_user)
    @viewer.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    install_privacy_jwks
    r2_fast_timeouts
  end

  teardown do
    Flipper.disable(:ship_screenshots)
    uninstall_privacy_jwks
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
  end

  def sign_in(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def processed(seed)
    bytes = r2_webp(seed)
    ShipImages::Processed.new(content: bytes, width: 8, height: 6, byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes))
  end

  # Uploads as the app does with the flag on: the object is put, the row is saved with a key and no bytes.
  def upload_everything
    r2_flag_on do
      ship = a_ship_for_images
      shot = ShipImage.new(ship: ship, user: @teen, position: 1, alt: "A screenshot")
      ImageStore::Slots::SHIP.attach(shot, processed(1))
      shot.width = 8
      shot.height = 6
      shot.save!

      profile = SlackProfile.new(user: @teen, use_name: true, use_picture: true, display_name: "Teen", status: "ok", fetched_at: Time.current)
      profile.attach_picture(processed(2))
      profile.save!

      item = ShopItem.find_by!(key: "tshirt")
      item.attach_image(processed(3))
      item.save!

      boss_image = BossImage.new(alt: "A boss")
      boss_image.attach(processed(4))
      boss_image.save!
      boss = make_boss(boss_image: boss_image)
      { ship: ship, shot: shot, profile: profile, item: item, boss_image: boss_image, boss: boss }
    end
  end

  test "upload, backfill, read through the app, delete the person, drain: the bucket keeps only what was never theirs" do
    made = upload_everything
    assert_equal 4, @r2.keys.size
    assert_equal [ true, true, true, true ], [ made[:shot], made[:profile], made[:item], made[:boss_image] ].map { |record| record.stored_in_r2? }
    assert_nil made[:shot].class.where(id: made[:shot].id).pick(:content), "a flag-on upload keeps no bytes in Postgres"

    # A second screenshot that is still in Postgres (uploaded before the flag was ever on), moved by the backfill.
    pg = pg_row(ImageStore::Slots::SHIP, 5)
    assert_equal 1, ImageStore::Backfill.call("ship_images", ImageStore::Slots::SHIP, apply: true).moved
    assert_equal 5, @r2.keys.size
    assert_equal pg.bytes, bytes_of(pg), "the Postgres copy of a backfilled row is still there"

    # Read everything through the app: owner and viewer, public and private routes. Nothing redirects to R2.
    sign_in(@teen)
    get "/ships/#{made[:ship].id}/images/1"
    assert_response :success
    assert_equal r2_webp(1), response.body.b
    assert_equal "private, no-store", response.headers["Cache-Control"]
    get "/ships/#{made[:ship].id}/images/2"
    assert_response :success
    assert_equal pg.bytes, response.body.b, "a backfilled row is read from R2, and the bytes are the same"
    get "/shop/items/tshirt/image"
    assert_response :success
    assert_equal r2_webp(3), response.body.b
    get "/bosses/#{made[:boss].id}/art"
    assert_response :success
    assert_equal r2_webp(4), response.body.b
    sign_in(@viewer)
    get "/players/#{@teen.public_slug}/avatar"
    assert_response :success
    assert_equal r2_webp(2), response.body.b
    assert_nil response.headers["Location"]

    # The privacy API deletes the teen: the rows cascade away, their objects are queued in the same transaction.
    R2Deletion.delete_all
    token = privacy_token(privacy_claims(subject: privacy_subject(identity_id: @teen.hca_uid)))
    privacy_call("delete", token)
    assert_response :ok
    assert_not User.exists?(@teen.id)
    assert_equal 3, R2Deletion.pending.count, "the keyed screenshots (two) and the Slack picture"
    assert_equal 5, @r2.keys.size, "nothing is deleted from R2 inside the request"

    perform_enqueued_jobs only: ImageStore::DrainJob

    kept = [ made[:item], made[:boss_image] ].map { |record| record.reload && record.image_slot.then { |slot| record[slot.key] } }
    assert_equal kept.sort, @r2.keys, "only the shop and boss objects are left"
    assert_equal 0, R2Deletion.pending.count

    # A replayed drain, and a sweep, find nothing to do.
    requests = @r2.request_count
    assert_equal [ 0, 0, 0, 0 ], ImageStore::Deletions.drain.to_h.values
    assert_equal requests, @r2.request_count
    assert_equal 0, ImageStore::Sweep.call(now: 25.hours.from_now).orphans
  end

  test "turning the flag off strands nothing: a keyed row is read from R2, and a new picture goes to Postgres" do
    made = upload_everything

    sign_in(@teen)
    get "/ships/#{made[:ship].id}/images/1"
    assert_response :success
    assert_equal r2_webp(1), response.body.b

    second = ShipImage.new(ship: made[:ship], user: @teen, position: 2, width: 8, height: 6)
    ImageStore::Slots::SHIP.attach(second, processed(9)) # flag off: write_mode is :postgres
    second.save!
    assert_not second.stored_in_r2?
    assert_equal r2_webp(9), second.class.where(id: second.id).pick(:content).b
  end
end
