require "test_helper"
require_relative "../support/slack_profiles_helper"

# GET /players/:slug/avatar with the R2 option: a picture kept in R2 is served through the app with the same rules and headers as a Postgres one,
# a matching ETag is a 304 that needs no R2 call and no bytes, and an R2 failure is a 503, never a 404 or another picture.
class R2PlayerAvatarsTest < ActionDispatch::IntegrationTest
  include SlackProfilesHelper
  include R2StubHelper

  setup do
    @viewer = users(:onboarded)
    @owner = make_player("grace", name: "Gracie")
    r2_fast_timeouts
  end

  teardown { reset_omniauth }

  def avatar_path_for(user) = "/players/#{user.public_slug}/avatar"

  # A profile whose picture is in R2 (as a flag-on refresh makes it).
  def r2_profile(user = @owner, seed: 1)
    stored = r2_put_picture(:avatar, seed)
    SlackProfile.create!(user: user, use_name: true, use_picture: true, display_name: "Gracie", picture: nil, picture_storage_key: stored.key,
                         picture_storage_content_type: stored.content_type, picture_sha256: stored.sha256, picture_bytes: stored.byte_size,
                         status: "ok", fetched_at: Time.current)
  end

  def postgres_profile(user = @owner, seed: 2)
    bytes = r2_webp(seed)
    SlackProfile.create!(user: user, use_name: true, use_picture: true, display_name: "Gracie", picture: bytes, picture_sha256: Digest::SHA256.hexdigest(bytes),
                         picture_bytes: bytes.bytesize, status: "ok", fetched_at: Time.current)
  end

  def gets_so_far = @r2.requests_for(:get).size

  test "a picture kept in R2 is served with the same headers as a Postgres one" do
    r2_profile(seed: 1)
    sign_in_as @viewer

    get avatar_path_for(@owner)

    assert_response :success
    assert_equal r2_webp(1), response.body.b
    assert_equal "image/webp", response.media_type
    assert_includes response.headers["Cache-Control"], "private"
    assert_includes response.headers["Cache-Control"], "must-revalidate"
    assert_not_includes response.headers["Cache-Control"], "public"
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_equal "inline", response.headers["Content-Disposition"].to_s.split(";").first
    assert_predicate response.headers["ETag"], :present?
    assert_nil response.headers["Location"]
    assert_not_includes response.headers.to_h.values.join(" "), @r2.url
  end

  test "a row with a key is served from R2 with the flag off" do
    r2_profile(seed: 1)
    sign_in_as @viewer

    get avatar_path_for(@owner)

    assert_equal r2_webp(1), response.body.b
    assert_equal 1, gets_so_far
  end

  test "a matching ETag is a 304 with no R2 request and without loading the picture bytes" do
    r2_profile(seed: 1)
    sign_in_as @viewer
    get avatar_path_for(@owner)
    etag = response.headers["ETag"]
    gets = gets_so_far
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/"slack_profiles"\."picture"[ ,]/) }

    get avatar_path_for(@owner), headers: { "If-None-Match" => etag }
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_response :not_modified
    assert_empty response.body
    assert_equal gets, gets_so_far
    assert_empty statements, "a 304 must not read the picture"
  end

  test "a Postgres picture still comes from Postgres and R2 is never asked" do
    postgres_profile(seed: 2)
    sign_in_as @viewer

    get avatar_path_for(@owner)

    assert_equal r2_webp(2), response.body.b
    assert_equal 0, @r2.request_count
  end

  test "the access rules are unchanged: signed out and not onboarded never reach R2, a switched-off or missing picture is the same 404" do
    r2_profile(seed: 1)
    get avatar_path_for(@owner)
    assert_redirected_to root_path
    sign_in_as users(:new_user)
    get avatar_path_for(@owner)
    assert_redirected_to onboarding_path
    assert_equal 0, gets_so_far

    SlackProfile.where(user_id: @owner.id).update_all(use_picture: false)
    sign_in_as @viewer
    get avatar_path_for(@owner)
    assert_response :not_found
    assert_equal 0, gets_so_far
  end

  test "R2 down: a bare 503 with Retry-After and no caching, then the same address works again" do
    r2_profile(seed: 1)
    sign_in_as @viewer
    @r2.fail_all(:get, status: 500)

    get avatar_path_for(@owner)

    assert_response :service_unavailable
    assert_equal "5", response.headers["Retry-After"]
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_nil response.headers["ETag"]
    assert_empty response.body

    @r2.clear_failures
    ImageStore.reset!
    get avatar_path_for(@owner)
    assert_response :success
    assert_equal r2_webp(1), response.body.b
  end

  test "a keyed row with R2 half set up (credentials, no usable endpoint) is a 503 and nothing leaves this machine" do
    r2_profile(seed: 1)
    sign_in_as @viewer
    ENV.delete("R2_ENDPOINT") # the SDK's own default endpoint is Amazon's: NoRealNetwork raises (an Exception, not a 503) if anything tries it
    ImageStore.reset!
    assert_not ImageStore.configured?
    gets = gets_so_far

    get avatar_path_for(@owner)

    assert_response :service_unavailable
    assert_equal "5", response.headers["Retry-After"]
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_empty response.body
    assert_equal gets, gets_so_far
  end

  test "a missing object, a wrong-sized body and a timeout are 503s too" do
    profile = r2_profile(seed: 1)
    sign_in_as @viewer

    @r2.timeout(:get, times: 2)
    get avatar_path_for(@owner)
    assert_response :service_unavailable

    ImageStore.reset!
    @r2.corrupt(:get)
    get avatar_path_for(@owner)
    assert_response :service_unavailable

    ImageStore.reset!
    @r2.delete_directly(profile.picture_storage_key)
    get avatar_path_for(@owner)
    assert_response :service_unavailable
  end

  test "the profile page uses the app's address for an R2 picture and never the bucket's" do
    profile = r2_profile(seed: 1)
    sign_in_as @viewer

    get player_path(@owner.public_slug)

    assert_response :success
    assert_match %r{/players/#{@owner.public_slug}/avatar\?v=#{profile.picture_sha256.first(10)}}, response.body
    assert_not_includes response.body, @r2.url
    assert_not_includes response.body, profile.picture_storage_key
  end
end
