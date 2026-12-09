require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/profiles_helper"

class RackAttackTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ProfilesHelper

  # Throttle keys are Time.now.to_i / period, so a test that sends limit + 1 requests can straddle a window
  # boundary (a slow first request is enough) and see the count reset. Freezing time at the very start of a
  # window keeps every request in the same one.
  WINDOW_START = Time.utc(2030, 1, 1, 12, 0, 0)

  setup do
    travel_to WINDOW_START
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
  end

  teardown do
    reset_omniauth
    Rack::Attack.cache.store.clear
    Rack::Attack.enabled = false
    travel_back
  end

  test "throttle counters use a real store, not the null Rails.cache" do
    assert_instance_of ActiveSupport::Cache::MemoryStore, Rack::Attack.cache.store.then { |store| store.respond_to?(:store) ? store.store : store }
  end

  test "auth request phase is limited to 60 POSTs a minute per IP, enough for a classroom sharing one address" do
    60.times { post "/auth/hack_club", headers: { "REMOTE_ADDR" => "203.0.113.7" } }
    assert_not_equal 429, response.status
    post "/auth/hack_club", headers: { "REMOTE_ADDR" => "203.0.113.7" }
    assert_response :too_many_requests
    post "/auth/hack_club", headers: { "REMOTE_ADDR" => "203.0.113.8" }
    assert_not_equal 429, response.status
  end

  test "profile pages and pictures are limited per signed-in person, not per address" do
    viewer = users(:onboarded)
    other = users(:new_user)
    sign_in_as viewer
    slug = other.public_slug
    shared = { "REMOTE_ADDR" => "203.0.113.90" }
    240.times { |i| get(i.even? ? player_path(slug) : player_avatar_path(slug), headers: shared) }
    assert_not_equal 429, response.status
    get player_avatar_path(slug), headers: shared
    assert_response :too_many_requests
    get "/players/#{slug}", headers: shared
    assert_response :too_many_requests, "the page and the picture share one allowance"

    reset!
    sign_in_as other
    get player_path(viewer.public_slug), headers: shared
    assert_not_equal 429, response.status, "another person at the same address has their own allowance"
  end

  test "adding projects is limited per signed-in person (30 an hour), however the address or the URL is spelled" do
    user = users(:onboarded)
    user.projects.destroy_all
    sign_in_as user
    shared = { "REMOTE_ADDR" => "203.0.113.120" }
    30.times { |i| post projects_path, params: { project: { name: "P#{i}" }, form_token: "t#{i}" }, headers: shared }
    assert_not_equal 429, response.status
    post "/projects.json", params: { project: { name: "One too many" } }, headers: shared
    assert_response :too_many_requests
    get projects_path, headers: shared
    assert_not_equal 429, response.status, "reading the page is not limited"

    reset!
    sign_in_as users(:new_user)
    post projects_path, params: { project: { name: "Theirs" } }, headers: shared
    assert_not_equal 429, response.status, "another person at the same address has their own allowance"
  end

  # Z2 review: Rails (and OmniAuth) answer to a format suffix, a repeated slash and, for OmniAuth, a different letter case, so a
  # throttle that matches the exact path is walked around by changing the URL. Every spelling shares one bucket.
  test "a format suffix, extra slashes or other letter case do not get around a throttle" do
    ip = { "REMOTE_ADDR" => "203.0.113.60" }
    30.times { |i| post(i.even? ? "/admin/projects/5/ok.json" : "//admin/projects/5/ok/", headers: ip) }
    post "/admin/projects/5/ok", headers: ip
    assert_response :too_many_requests, "30 review POSTs in any spelling use up the minute"

    # Sign-in starts share one per-address bucket (the old address round trip, which had its own rules, no longer exists).
    sign_in_ip = { "REMOTE_ADDR" => "203.0.113.61" }
    paths = %w[/auth/hack_club /Auth/Hack_Club /auth/hack_club.json //auth/hack_club/]
    60.times { |i| post paths[i % paths.size], headers: sign_in_ip }
    post "/auth/hack_club", headers: sign_in_ip
    assert_response :too_many_requests
  end

  test "every staff write shares a generous per-address limit on top of the specific ones, in any spelling" do
    ip = { "REMOTE_ADDR" => "203.0.113.63" }
    120.times { |i| patch(i.even? ? "/admin/ships/1/approve" : "/Admin//ships/1/reject.json", headers: ip) }
    assert_not_equal 429, response.status
    patch "/admin/merch/1/fulfill", headers: ip
    assert_response :too_many_requests
    get "/admin/ships", headers: ip
    assert_not_equal 429, response.status, "reading is not counted"
  end

  test "team invite links are limited to 30 a minute per IP, so tokens cannot be guessed in bulk" do
    30.times { get "/team/join/#{'a' * 16}", headers: { "REMOTE_ADDR" => "203.0.113.20" } }
    get "/team/join/#{'a' * 16}", headers: { "REMOTE_ADDR" => "203.0.113.20" }
    assert_response :too_many_requests
    get "/team/join/#{'a' * 16}", headers: { "REMOTE_ADDR" => "203.0.113.21" }
    assert_not_equal 429, response.status
  end

  test "staff user writes are limited to 30 a minute per IP and reads to 120, in separate buckets" do
    30.times { post "/admin/users/1/coins", headers: { "REMOTE_ADDR" => "203.0.113.30" } }
    assert_not_equal 429, response.status
    post "/admin/users/1/coins", headers: { "REMOTE_ADDR" => "203.0.113.30" }
    assert_response :too_many_requests
    get "/admin/users", headers: { "REMOTE_ADDR" => "203.0.113.30" }
    assert_not_equal 429, response.status, "reading has its own bucket"
    post "/admin/users/1/coins", headers: { "REMOTE_ADDR" => "203.0.113.31" }
    assert_not_equal 429, response.status

    120.times { get "/admin/users", headers: { "REMOTE_ADDR" => "203.0.113.32" } }
    assert_not_equal 429, response.status
    get "/admin/users", headers: { "REMOTE_ADDR" => "203.0.113.32" }
    assert_response :too_many_requests
  end

  test "Check again is allowed 120 times a minute per address, so a classroom behind one address is not blocked, and a signed-in person still gets 20" do
    120.times { |i| post "/dashboard/commit/check", headers: { "REMOTE_ADDR" => "203.0.113.40" } }
    assert_not_equal 429, response.status
    post "/dashboard/commit/check", headers: { "REMOTE_ADDR" => "203.0.113.40" }
    assert_response :too_many_requests
    post "/dashboard/commit/check", headers: { "REMOTE_ADDR" => "203.0.113.41" }
    assert_not_equal 429, response.status

    sign_in_as(users(:onboarded))
    20.times { post "/dashboard/commit/check", headers: { "REMOTE_ADDR" => "203.0.113.42" } }
    assert_not_equal 429, response.status
    post "/dashboard/commit/check", headers: { "REMOTE_ADDR" => "203.0.113.42" }
    assert_response :too_many_requests
  end

  test "a spoofed leading X-Forwarded-For entry does not reset the limit behind a proxy" do
    61.times do |i|
      post "/auth/hack_club", headers: { "REMOTE_ADDR" => "10.0.0.2", "X-Forwarded-For" => "198.51.100.#{i}, 203.0.113.9" }
    end
    assert_response :too_many_requests
  end

  test "dev_login is throttled too" do
    61.times { post "/dev_login", headers: { "REMOTE_ADDR" => "203.0.113.20" } }
    assert_response :too_many_requests
  end
end
