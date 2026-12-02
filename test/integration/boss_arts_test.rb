require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/admin_sign_in"

# GET /bosses/:id/art: a boss's own picture from the library, public like the shop item pictures (BossArtsController).
class BossArtsTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include AdminSignIn

  setup do
    @image = make_boss_image(alt: "A tall boss", width: 64, height: 32)
    @boss = make_boss(boss_image: @image)
  end

  test "the picture is served to anyone, as a WebP, with a private day-long cache and an ETag" do
    get @boss.art_path
    assert_response :success
    assert_equal "image/webp", response.media_type
    assert_equal BossImage.content_for(@image.id), response.body.b
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_equal "sandbox", response.headers["Content-Security-Policy"]
    assert_equal "inline", response.headers["Content-Disposition"].to_s.split(";").first
    cache = response.headers["Cache-Control"].to_s
    assert_includes cache, "max-age=86400"
    assert_includes cache, "private"
    assert_not_includes cache, "public"
    assert_predicate response.headers["ETag"], :present?
  end

  test "no login is needed and no cookie is set" do
    get @boss.art_path
    assert_response :success
    assert_nil response.headers["Set-Cookie"]
    assert_empty cookies.to_hash
  end

  test "a repeat request with the ETag gets a 304 and no body" do
    get @boss.art_path
    etag = response.headers["ETag"]
    get @boss.art_path, headers: { "If-None-Match" => etag }
    assert_response :not_modified
    assert_empty response.body
  end

  test "a boss with another picture has a new version in its URL and a new ETag" do
    first_path = @boss.art_path
    get first_path
    first_etag = response.headers["ETag"]
    other = make_boss_image(color: [ 9, 9, 200 ])
    @boss.update!(boss_image: other)
    assert_not_equal first_path, @boss.reload.art_path
    get @boss.art_path
    assert_not_equal first_etag, response.headers["ETag"]
    assert_equal BossImage.content_for(other.id), response.body.b
  end

  test "the URL works without the version parameter too" do
    get "/bosses/#{@boss.id}/art"
    assert_response :success
    assert_equal "image/webp", response.media_type
  end

  test "a boss with no picture, an unknown id and a badly formed id are all a plain 404" do
    Boss.where(id: @boss.id).update_all(ended_at: Time.utc(2026, 11, 14))
    plain = make_boss(spawned_at: Time.utc(2026, 11, 14), number: 2)
    get "/bosses/#{plain.id}/art"
    assert_response :not_found
    get "/bosses/0/art"
    assert_response :not_found
    get "/bosses/#{'9' * 30}/art"
    assert_response :not_found
    get "/bosses/abc/art"
    assert_response :not_found
    assert_empty response.body.to_s.scan(/ActiveRecord|RecordNotFound/)
  end

  test "a library picture no boss has used yet cannot be fetched here, by its own id or any other" do
    unused = make_boss_image
    get "/bosses/#{unused.id + 5000}/art"
    assert_response :not_found
    get "/bosses/#{unused.id}/art" # the id is read as a BOSS id; if it happens to be a boss, that boss's picture is served, never this one
    assert_not_equal BossImage.content_for(unused.id), response.body.b
  end

  test "a disabled picture is still served for the boss that already uses it" do
    @image.update!(enabled: false)
    get @boss.art_path
    assert_response :success
    assert_equal BossImage.content_for(@image.id), response.body.b
  end

  test "a defeated boss's picture is still served (history pages and old tabs show it)" do
    Boss.where(id: @boss.id).update_all(defeated_at: Time.utc(2026, 11, 14), ended_at: Time.utc(2026, 11, 14))
    make_boss(spawned_at: Time.utc(2026, 11, 14), number: 2)
    get @boss.art_path
    assert_response :success
  end

  test "a boss that has lost its picture is a 404, never an error page" do
    # The database refuses to delete a picture a boss uses, so a boss never points at a missing picture; the closest state is no picture at all.
    Boss.where(id: @boss.id).update_all(boss_image_id: nil)
    get "/bosses/#{@boss.id}/art"
    assert_response :not_found
  end

  test "the route takes no format suffix and no other verb" do
    get "/bosses/#{@boss.id}/art.png"
    assert_response :not_found
    post "/bosses/#{@boss.id}/art"
    assert_response :not_found
  end

  test "the response carries no personal data and the URL is same-origin" do
    get @boss.art_path
    assert_no_match(/hca_uid|display_name|slack/i, response.headers.to_h.inspect)
    assert_match(%r{\A/bosses/\d+/art\?v=\h{12}\z}, @boss.art_path)
  end

  test "the bytes are read once for the picture, not for the lookup" do
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/"content"/) }
    get @boss.art_path
    assert_equal 1, statements.size, statements.inspect

    statements.clear
    get @boss.art_path, headers: { "If-None-Match" => response.headers["ETag"] }
    ActiveSupport::Notifications.unsubscribe(subscriber)
    assert_response :not_modified
    assert_empty statements, "a cache hit never reads the bytes"
  end
end
