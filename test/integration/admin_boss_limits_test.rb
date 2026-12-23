require "test_helper"
require_relative "../support/ship_images_helper"

# Rate limits and the early size check on every path under /admin/bosses (config/initializers/rack_attack.rb). They sit in front of the app,
# so they apply to anyone who can reach the path, signed in or not.
class AdminBossLimitsTest < ActionDispatch::IntegrationTest
  include ShipImagesHelper

  WINDOW_START = Time.utc(2030, 1, 1, 12, 0, 0)
  # Every write route under the prefix, with the verb it takes.
  WRITES = [
    [ :post, "/admin/bosses" ], [ :post, "/admin/bosses/images" ], [ :patch, "/admin/bosses/images/1" ], [ :put, "/admin/bosses/images/1" ], [ :delete, "/admin/bosses/images/1" ],
    [ :patch, "/admin/bosses/names" ], [ :put, "/admin/bosses/names" ], [ :patch, "/admin/bosses/settings" ], [ :put, "/admin/bosses/settings" ]
  ].freeze

  setup do
    travel_to WINDOW_START
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
  end

  teardown do
    Rack::Attack.cache.store.clear
    Rack::Attack.enabled = false
    travel_back
  end

  # A small upload limit for the tests that send a body bigger than it, so they do not have to build 25 MB strings.
  def with_small_limit(&block)
    small = Bosses::ArtConfig.current.with(max_upload_bytes: 100_000)
    stub_method(Bosses::ArtConfig, :current, -> { small }, &block)
  end

  def too_big_body(extra = 10) = "--x\r\n" + ("a" * (Bosses::ArtConfig.current.max_request_bytes + extra)) + "\r\n--x--\r\n"

  test "writes under /admin/bosses are limited to 60 a minute per address, across all the new paths" do
    ip = { "REMOTE_ADDR" => "203.0.113.60" }
    60.times { |index| send(*WRITES[index % WRITES.size], headers: ip) }
    assert_not_equal 429, response.status
    WRITES.each do |verb, path|
      send(verb, path, headers: ip)
      assert_response :too_many_requests, "#{verb.upcase} #{path} is not counted"
    end
    patch "/admin/bosses/settings", headers: { "REMOTE_ADDR" => "203.0.113.61" }
    assert_not_equal 429, response.status, "another address is not affected"
  end

  test "reading the admin boss pages is not part of that limit" do
    70.times { get [ "/admin/bosses", "/admin/bosses/images", "/admin/bosses/names" ][_1 % 3], headers: { "REMOTE_ADDR" => "203.0.113.62" } }
    assert_not_equal 429, response.status
  end

  test "a request bigger than a full upload of pictures is refused with a 413 before Rails reads it, on the library paths" do
    with_small_limit do
      limit = Bosses::ArtConfig.current.max_request_bytes
      assert_equal (5 * 100_000) + 1.megabyte, limit
      big = upload_file("RIFF".b + ("a".b * (limit + 10)), name: "big.png")

      post "/admin/bosses/images", params: { boss_image: { files: [ big ] } }, headers: { "REMOTE_ADDR" => "203.0.113.63" }
      assert_response :content_too_large
      assert_includes response.body, "That upload is too big. Each picture can be up to 0.1 MB and you can add 5 at a time."
      assert_equal 0, BossImage.count

      patch "/admin/bosses/images/1", params: { boss_image: { alt: "x", files: [ upload_file("RIFF".b + ("a".b * (limit + 10)), name: "big2.png") ] } }, headers: { "REMOTE_ADDR" => "203.0.113.64" }
      assert_response :content_too_large
    end
  end

  test "the real limit holds a full upload of five maximum-size pictures but not six" do
    real = Bosses::ArtConfig.from_hash(Rails.application.config_for(:game).fetch(:boss_art))
    assert_operator 5 * real.max_upload_bytes, :<, real.max_request_bytes
    assert_operator 6 * real.max_upload_bytes, :>, real.max_request_bytes
  end

  test "an upload within the limit is not stopped by the size check (the admin check then answers 404)" do
    files = Array.new(3) { |index| upload_file(png_bytes(30, 30, [ index, 5, 5 ]), name: "ok#{index}.png") }
    post "/admin/bosses/images", params: { boss_image: { files: files } }, headers: { "REMOTE_ADDR" => "203.0.113.65" }
    assert_response :not_found
  end

  test "a percent-encoded id or a multipart/mixed body does not get around the size check or the write limit" do
    with_small_limit do
      patch "/admin/bosses/images/%31", headers: { "REMOTE_ADDR" => "203.0.113.66", "CONTENT_TYPE" => "multipart/form-data; boundary=x" }, params: too_big_body
      assert_response :content_too_large
      get "/admin/bosses/images/%31"
      assert_not_equal 413, response.status
      patch "/admin/bosses/images/1", headers: { "REMOTE_ADDR" => "203.0.113.67", "CONTENT_TYPE" => "multipart/mixed; boundary=x" }, params: too_big_body
      assert_response :content_too_large
      post "/admin/bosses/images", headers: { "REMOTE_ADDR" => "203.0.113.68", "CONTENT_TYPE" => "multipart/related; boundary=x", "CONTENT_LENGTH" => nil }, params: "--x--\r\n"
      assert_response :content_too_large
      patch "/Admin//Bosses/Images/1", headers: { "REMOTE_ADDR" => "203.0.113.70", "CONTENT_TYPE" => "multipart/form-data; boundary=x" }, params: too_big_body
      assert_response :content_too_large, "case and slashes do not matter"

      60.times { patch "/admin/bosses/images/%31", headers: { "REMOTE_ADDR" => "203.0.113.69" } }
      patch "/admin/bosses/images/%31", headers: { "REMOTE_ADDR" => "203.0.113.69" }
      assert_response :too_many_requests
    end
  end

  test "a urlencoded names or settings PATCH is not caught by the size rule, however long, only by the write limit" do
    long_list = (1..600).map { |number| "Name number #{number} " + ("x" * 40) }.join("\n")
    patch "/admin/bosses/names", params: { boss_names: { names: long_list, version: "x" } }, headers: { "REMOTE_ADDR" => "203.0.113.71" }
    assert_response :not_found, "it reaches the app (and the admin check), the size rule did not stop it"
    patch "/admin/bosses/settings", params: { boss_setting: { next_hp: "5", next_hp_per_hour: "2", lock_version: "0" } }, headers: { "REMOTE_ADDR" => "203.0.113.71" }
    assert_response :not_found
    patch "/admin/bosses/names", params: { boss_names: { names: "x" } }, headers: { "REMOTE_ADDR" => "203.0.113.71", "CONTENT_TYPE" => "application/x-www-form-urlencoded", "CONTENT_LENGTH" => nil }
    assert_not_equal 413, response.status
  end

  test "the thumbnail and public picture routes are reads: no write limit and no size rule" do
    62.times { get "/admin/bosses/images/1", headers: { "REMOTE_ADDR" => "203.0.113.72" } }
    assert_not_equal 429, response.status
    get "/bosses/1/art", headers: { "REMOTE_ADDR" => "203.0.113.72" }
    assert_not_equal 429, response.status
  end
end
