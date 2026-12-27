require "test_helper"
require_relative "../support/ships_test_support"

# A put that R2 stored but the client never saw succeed (the connection dropped after the store, the read timed out after it, the ETag disagreed) is
# reported to the person as "nothing was saved", yet the object is in the bucket. A failed put must queue its own key for deletion, so a teen's
# screenshot that the app said it had not kept never waits for the weekly r2:sweep (a dry run unless APPLY=1).
class R2FailedPutCleanupTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include R2StubHelper

  PROJECT_FIELDS = { repo_url: REPO, based_on_tutorial: "false" }.freeze

  setup do
    OmniAuth.config.test_mode = true
    Flipper.enable(:ship_screenshots)
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    r2_fast_timeouts
  end

  teardown do
    Flipper.disable(:ship_screenshots)
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def unaccounted_objects
    @r2.keys - R2Deletion.pending.pluck(:object_key) - ShipImage.where.not(storage_key: nil).pluck(:storage_key)
  end

  test "a screenshot upload whose put was stored by R2 but never acknowledged leaves no object nobody will delete" do
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
    @r2.drop(:put, after_store: true, times: 10)

    assert_no_difference([ "Ship.count", "ShipImage.count" ]) do
      r2_flag_on do
        post project_ships_path(@project), params: { project: PROJECT_FIELDS, ship: { description: "Built the cow physics." }, ship_action: "draft",
                                                     images: { "1" => { file: upload_file(png_bytes(31, 17), name: "me-at-home.png") } } }
      end
    end

    assert_response :unprocessable_content # the person is told nothing was saved
    assert_empty unaccounted_objects, "the object R2 stored is in the bucket with no row and no pending deletion"
  end

  test "ImageStore.put with an ETag that disagrees (integrity) leaves the stored object queued for deletion" do
    @r2.corrupt(:put)

    assert_raises(ImageStore::Unavailable) { ImageStore.put(kind: :avatar, bytes: r2_webp(2)) }

    assert_empty unaccounted_objects, "the object that failed the integrity check is still in the bucket and nothing will delete it"
  end

  test "ImageStore.put timing out after the store leaves the stored object queued for deletion" do
    @r2.slow(:put, 1.0, times: 10)

    assert_raises(ImageStore::Unavailable) { ImageStore.put(kind: :ship, bytes: r2_webp(3)) }
    sleep 1.3 # the stub finishes storing after the client gave up

    assert_empty unaccounted_objects
  end
end
