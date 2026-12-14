require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/bosses_helper"
require_relative "../support/hackatime_helper"
require_relative "../support/ship_images_helper"
require_relative "../support/analytics_helper"

# What the player pages cost per request (projects/battletown, "Performance"): the SQL statements a page may run, the blocking calls it may make,
# and the reads a warm process skips. The bounds are a little above today's counts: they are there to catch an N+1 or a new per-request write,
# not to forbid a small addition. Rack::Attack is off in tests (test_helper.rb) and Rails.cache is a null store, so these count the app's own work.
class PlayerPagesPerformanceTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include BossesHelper
  include HackatimeHelper
  include ShipImagesHelper
  include AnalyticsHelper

  BOUNDS = { shop: 16, shop_item: 16, boss_fighters: 16, settings: 16, landing: 10, avatar: 8, manifest: 2, item_image: 3 }.freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    make_boss
  end

  teardown do
    stop_fake_hackatime
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def statements_during
    statements = []
    callback = ->(*, payload) { statements << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    statements
  end

  def assert_statements_at_most(bound, path, **options)
    get path, **options # the first request may read the schema and settle days; the bound is for an ordinary visit
    statements = statements_during { get path, **options }
    assert_response :success
    assert_operator statements.size, :<=, bound, "#{path} ran #{statements.size} statements:\n#{statements.join("\n")}"
  end

  test "the player pages stay within their statement budgets" do
    give_coins(@user, 5_000)
    sign_in_as @user
    item = Prize.paid.first
    assert_statements_at_most BOUNDS[:shop], shop_path
    assert_statements_at_most BOUNDS[:shop_item], shop_item_path(item.key)
    assert_statements_at_most BOUNDS[:boss_fighters], boss_fighters_path, headers: { "Accept" => "application/json" }
    assert_statements_at_most BOUNDS[:settings], settings_path
    assert_statements_at_most BOUNDS[:manifest], "/manifest.json"
  end

  test "the landing page and a shop picture stay within their statement budgets for a signed-out visitor" do
    item = shop_items(:poster)
    item.attach_image(ShipImages::Processor.call(upload_file(png_bytes(64, 32)), config: ShopItems::Config.current))
    item.save!
    assert_statements_at_most BOUNDS[:landing], root_path
    assert_statements_at_most BOUNDS[:item_image], item.image_path
  end

  test "a player's picture stays within its statement budget" do
    other = users(:new_user)
    bytes = (+"RIFF" << "WEBPfakepicture").b
    SlackProfile.create!(user_id: other.id, use_picture: true, picture: bytes, picture_sha256: Digest::SHA256.hexdigest(bytes),
                         picture_bytes: bytes.bytesize, status: "ok")
    sign_in_as @user
    assert_statements_at_most BOUNDS[:avatar], player_avatar_path(other.public_slug)
  end

  test "a dashboard with no project yet asks Hackatime once, for the list" do
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => [ { "name" => "space-farm" }, { "name" => "second" } ] } ] }
    connect_hackatime(@user)
    @user.projects.destroy_all
    sign_in_as @user
    fake.requests.clear
    get dashboard_path
    assert_response :success
    assert_equal 1, fake.requests_for("GET", "/api/v1/authenticated/projects").size
    assert_select "input[value='space-farm']"
    assert_select "input[value='second']"
    assert_equal 0, @user.projects.count, "two names: nothing is linked behind the player's back"
  end

  test "a dashboard with one Hackatime project links nothing, offers that name, and asks Hackatime once" do
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => [ { "name" => "only-one" } ] } ] }
    connect_hackatime(@user)
    @user.projects.destroy_all
    sign_in_as @user
    fake.requests.clear
    get dashboard_path
    assert_equal 0, @user.projects.count
    assert_select "input[value='only-one'][checked]"
    assert_equal 1, fake.requests_for("GET", "/api/v1/authenticated/projects").size
  end

  test "a warm process serves a shop picture again without reading its bytes" do
    item = shop_items(:poster)
    item.attach_image(ShipImages::Processor.call(upload_file(png_bytes(64, 32)), config: ShopItems::Config.current))
    item.save!
    ProcessCache.use(ActiveSupport::Cache::MemoryStore.new) do
      get item.image_path
      first = response.body.b
      statements = statements_during { get item.image_path }
      assert_response :success
      assert_equal first, response.body.b
      assert statements.none? { |sql| sql.include?("image_content") }, statements.join("\n")
    end
  end

  test "a replaced shop picture is a new key, so a warm process never serves the old bytes" do
    item = shop_items(:poster)
    item.attach_image(ShipImages::Processor.call(upload_file(png_bytes(64, 32)), config: ShopItems::Config.current))
    item.save!
    ProcessCache.use(ActiveSupport::Cache::MemoryStore.new) do
      get item.image_path
      old = response.body.b
      replacement = ShipImages::Processor.call(upload_file(png_bytes(32, 64)), config: ShopItems::Config.current)
      item.reload.attach_image(replacement)
      item.save!
      get item.reload.image_path
      assert_response :success
      assert_equal replacement.content, response.body.b
      assert_not_equal old, response.body.b
    end
  end

  test "a warm process records a player's day of presence once, then reads nothing for it" do
    sign_in_as @user
    ProcessCache.use(ActiveSupport::Cache::MemoryStore.new) do
      get settings_path, headers: browser_headers
      assert AnalyticsSiteDay.exists?(user_id: @user.id)
      statements = statements_during { get settings_path, headers: browser_headers }
      assert statements.none? { |sql| sql.include?("analytics_site_days") }, statements.join("\n")
    end
  end
end
