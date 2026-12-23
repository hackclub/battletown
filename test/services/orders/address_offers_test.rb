require "test_helper"
require_relative "../../support/fake_hca"
require_relative "../../support/shop_helper"
require_relative "../../support/hackatime_helper"
require_relative "../../support/dev_env_helper"

# Orders::AddressOffers: the checkout's address list from the stored Hack Club Auth credential, against a fake Hack Club Auth over a
# real socket. No controller or view is involved.
class Orders::AddressOffersTest < ActiveSupport::TestCase
  include ShopTestHelper
  include HackatimeHelper # capture_logs
  include DevEnvHelper

  DRAFT = "0123456789abcdef0123456789abcdef".freeze

  setup do
    @user = users(:onboarded)
    @fake = FakeHca.new(sub: @user.hca_uid)
    @fake.me_with(FakeHca.address("addr_home", primary: true), FakeHca.address("addr_school"))
    @http = Hca::Http.new(base_url: @fake.url, open_timeout: 1, read_timeout: 1)
    @params = { "purpose" => "checkout", "item" => "tshirt", "draft" => DRAFT }
  end

  teardown { @fake.stop }

  def keep_token!(token = FakeHca::ACCESS_TOKEN, **extra) = HcaCredential.capture!(@user, { token: token, scope: "openid address", expires_in: 3600 }.merge(extra))

  def load_addresses(params = @params, **options) = Orders::AddressOffers.call(user: @user, params: params, http: @http, **options)

  def me_requests = @fake.requests_for("GET", "/api/v1/me")

  test "reads the addresses with the stored token, stores them as an encrypted offer, and notes the use" do
    credential = keep_token!

    result = load_addresses

    assert_equal :ok, result.state
    assert_not result.reused
    assert_equal %w[addr_home addr_school], result.addresses.map(&:id), "the primary comes first"
    assert_equal "Bearer #{FakeHca::ACCESS_TOKEN}", me_requests.first.headers["authorization"]
    offer = AddressOffer.live_for(@user, DRAFT)
    assert_equal result.offer, offer
    assert_equal %w[addr_home addr_school], offer.addresses.map(&:id)
    assert_not_includes AddressOffer.connection.select_value("SELECT payload FROM address_offers WHERE id = #{offer.id}"), "Example Street"
    assert_not_nil credential.reload.last_used_at
    assert_equal Orders::AddressOffers::Context.new(purpose: "checkout", draft_key: DRAFT, item_key: "tshirt", order_id: nil), result.context
  end

  test "a live offer for the same checkout is reused: no call to Hack Club Auth, not even a credential needed" do
    keep_token!
    load_addresses
    HcaCredential.delete_all

    result = load_addresses

    assert_equal :ok, result.state
    assert result.reused
    assert_equal %w[addr_home addr_school], result.addresses.map(&:id)
    assert_equal 1, me_requests.size
  end

  test "check again (refresh) asks Hack Club Auth again and replaces the offer" do
    keep_token!
    load_addresses
    @fake.me_with(FakeHca.address("addr_new", primary: true))

    result = load_addresses(refresh: true)

    assert_equal :ok, result.state
    assert_not result.reused
    assert_equal %w[addr_new], result.addresses.map(&:id)
    assert_equal 2, me_requests.size
    assert_equal %w[addr_new], AddressOffer.live_for(@user, DRAFT).addresses.map(&:id)
  end

  test "an expired offer is not reused" do
    keep_token!
    load_addresses
    travel 16.minutes do
      keep_token!
      assert_not load_addresses.reused
    end
    assert_equal 2, me_requests.size
  end

  test "no address saved is :empty, stores no offer, and removes an older one so a deleted address cannot be picked" do
    keep_token!
    load_addresses
    @fake.me_with

    result = load_addresses(refresh: true)

    assert_equal :empty, result.state
    assert_empty result.addresses
    assert_nil AddressOffer.live_for(@user, DRAFT)
  end

  test "addresses that cannot be posted are skipped and counted; all of them skipped is :empty" do
    keep_token!
    @fake.me_with(FakeHca.address("addr_nostreet", line_1: nil))

    result = load_addresses

    assert_equal :empty, result.state
    assert_equal 1, result.skipped
  end

  test "a missing credential is :reauth and Hack Club Auth is not called" do
    result = load_addresses

    assert_equal :reauth, result.state
    assert_empty me_requests
  end

  test "an expired credential is :reauth, is kept (not deleted) but unused, and Hack Club Auth is not called" do
    keep_token!(expires_in: 60)

    travel 2.minutes do
      assert_equal :reauth, load_addresses.state
      assert_equal 1, HcaCredential.count
      assert_not HcaCredential.first.usable?
    end
    assert_empty me_requests
  end

  test "a credential past the 30 day cap is :reauth even if Hack Club Auth said six months" do
    keep_token!(expires_in: 180.days.to_i)

    travel 31.days do
      assert_equal :reauth, load_addresses.state
    end
    assert_equal 1, HcaCredential.count, "past the cap it is never used, but it is not deleted"
    assert_empty me_requests
  end

  test "a credential marked for sign-in again is :reauth, and stays" do
    keep_token!.update_columns(needs_reauth: true)
    assert_equal :reauth, load_addresses.state
    assert_equal 1, HcaCredential.count
    assert_empty me_requests
  end

  test "a token Hack Club Auth refuses (401) is :reauth and the row is deleted" do
    keep_token!("idntk.revoked-by-the-player-0123456789")

    result = load_addresses

    assert_equal :reauth, result.state
    assert_equal 1, me_requests.size
    assert_equal 0, HcaCredential.count
    assert_equal :reauth, load_addresses.state, "and the next try does not call again"
    assert_equal 1, me_requests.size
  end

  test "a token that cannot be decrypted is :reauth, and the row stays until the next sign-in replaces it" do
    credential = keep_token!
    HcaCredential.connection.execute("UPDATE hca_credentials SET access_token = '{\"p\":\"garbage\",\"h\":{}}' WHERE id = #{credential.id}")

    assert_equal :reauth, load_addresses.state
    assert_equal 1, HcaCredential.count
  end

  test "Hack Club Auth down, rate limited or broken is :unavailable, and the credential stays" do
    keep_token!
    [ [ 503, {} ], [ 500, {} ], [ 429, {} ], [ 200, "not json" ], [ 302, {} ] ].each do |response|
      @fake.me = response
      assert_equal :unavailable, load_addresses.state, response.inspect
    end
    assert_equal 1, HcaCredential.count
    assert_equal 0, AddressOffer.count
  end

  test "a timeout is :unavailable" do
    keep_token!
    @fake.on("GET", "/api/v1/me") { |_req| (sleep 1.5; [ 200, {} ]) }
    http = Hca::Http.new(base_url: @fake.url, open_timeout: 0.3, read_timeout: 0.3)

    assert_equal :unavailable, Orders::AddressOffers.call(user: @user, params: @params, http: http).state
    assert_equal 1, HcaCredential.count
  end

  test "Hack Club Auth unreachable is :unavailable" do
    keep_token!
    @fake.stop
    assert_equal :unavailable, load_addresses.state
  end

  test "the default client uses short timeouts, because the endpoint is called from a page" do
    assert_operator Orders::AddressOffers::FETCH_TIMEOUT, :<=, 3
    keep_token!
    seen = nil
    original = Hca::Http.method(:new)
    Hca::Http.define_singleton_method(:new) { |**options| seen = options; original.call(base_url: options[:base_url] || "http://127.0.0.1:1", **options.except(:base_url)) }
    Orders::AddressOffers.call(user: @user, params: @params)
    assert_equal({ open_timeout: 3, read_timeout: 3 }, seen)
  ensure
    Hca::Http.define_singleton_method(:new, original) if original
  end

  test "an app Hack Club Auth does not offer addresses to is :not_available" do
    keep_token!
    @fake.me = [ 403, {} ]
    assert_equal :not_available, load_addresses.state
    @fake.me = [ 200, { "identity" => { "id" => "x" }, "scopes" => %w[openid] } ]
    assert_equal :not_available, load_addresses.state
    assert_equal 1, HcaCredential.count
  end

  test "a request that is not a checkout this person may make is :invalid and Hack Club Auth is not called" do
    keep_token!
    bad = [
      @params.merge("purpose" => "other"), @params.merge("purpose" => nil), @params.merge("item" => "no-such-item"), @params.merge("item" => %w[tshirt]),
      @params.merge("draft" => "short"), @params.merge("draft" => nil), @params.merge("draft" => DRAFT.upcase), { "purpose" => "change", "order_id" => "999999" },
      { "purpose" => "change", "order_id" => "1; DROP TABLE users" }
    ]
    bad.each { |params| assert_equal :invalid, load_addresses(params).state, params.inspect }
    assert_empty me_requests
  end

  test "someone who has not finished signing up gets :invalid" do
    keep_token!
    @user.update_columns(onboarded_at: nil)
    assert_equal :invalid, load_addresses.state
  end

  test "an item that is not posted, or the free sticker as a purchase, is :invalid" do
    keep_token!
    sticker = Prize.free_signup
    assert_equal :invalid, load_addresses(@params.merge("item" => sticker.key)).state if sticker
    digital = Prize.all.find { |prize| !prize.requires_shipping? }
    assert_equal :invalid, load_addresses(@params.merge("item" => digital.key)).state if digital
  end

  test "a draft that already made an order is :invalid" do
    keep_token!
    give_coins(@user, 500)
    verified!(@user)
    Shop::Purchase.call(user: @user, prize_key: "tshirt", idempotency_key: DRAFT)
    assert_equal :invalid, load_addresses.state
  end

  test "the free sticker is :invalid until 15 counted minutes are coded" do
    keep_token!
    assert_equal :invalid, load_addresses({ "purpose" => "sticker" }).state
    assert_nil AddressOffer.live_for(@user, "sticker")
  end

  test "the free sticker uses the draft key sticker, and is :invalid once claimed" do
    keep_token!
    unlock_sticker!(@user)
    result = load_addresses({ "purpose" => "sticker" })
    assert_equal [ :ok, "sticker" ], [ result.state, result.context.draft_key ]
    assert AddressOffer.live_for(@user, "sticker")

    Order.create!(user: @user, prize_key: Prize.free_signup.key, prize_name: "Sticker", coins: 0, kind: "signup_sticker", idempotency_key: "sticker-#{@user.id}")
    assert_equal :invalid, load_addresses({ "purpose" => "sticker" }).state
  end

  test "changing an order's address works for the owner's open order only, from order_id or the order-<id> draft" do
    keep_token!
    give_coins(@user, 500)
    verified!(@user)
    order = Shop::Purchase.call(user: @user, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8))
    assert order.address_changeable?

    from_id = load_addresses({ "purpose" => "change", "order_id" => order.id.to_s })
    assert_equal [ :ok, "order-#{order.id}", order.id ], [ from_id.state, from_id.context.draft_key, from_id.context.order_id ]
    assert_equal :ok, load_addresses({ "purpose" => "change", "draft" => "order-#{order.id}" }).state

    stranger = users(:new_user)
    stranger.update_columns(onboarded_at: Time.current, onboarding_step: 6)
    assert_equal :invalid, Orders::AddressOffers.call(user: stranger, params: { "purpose" => "change", "order_id" => order.id.to_s }, http: @http).state

    order.update_columns(status: "shipped", shipped_at: Time.current)
    assert_equal :invalid, load_addresses({ "purpose" => "change", "order_id" => order.id.to_s }).state
  end

  test "context_for checks a request without making any call" do
    assert_equal DRAFT, Orders::AddressOffers.context_for(user: @user, params: @params).draft_key
    assert_nil Orders::AddressOffers.context_for(user: nil, params: @params)
    assert_nil Orders::AddressOffers.context_for(user: @user, params: nil)
    assert_empty me_requests
  end

  test "it takes ActionController::Parameters too, and a nested value is just invalid" do
    keep_token!
    assert_equal :ok, load_addresses(ActionController::Parameters.new(@params)).state
    assert_equal :invalid, load_addresses(ActionController::Parameters.new(@params.merge("item" => { "a" => "b" }))).state
  end

  test "each real lookup fires address_loaded with the outcome only; a reused list fires nothing" do
    keep_token!
    load_addresses
    event = assert_tracked(:address_loaded, outcome: "ok")
    assert_equal({ "outcome" => "ok" }, event.props)
    load_addresses
    assert_equal 1, AnalyticsEvent.where(name: "address_loaded").count

    @fake.me = [ 503, {} ]
    load_addresses(refresh: true)
    assert_tracked(:address_loaded, outcome: "unavailable")
  end

  test "the other outcomes are tracked too" do
    assert_equal :reauth, load_addresses.state
    assert_tracked(:address_loaded, outcome: "reauth")
    keep_token!
    @fake.me_with
    load_addresses
    assert_tracked(:address_loaded, outcome: "empty")
    @fake.me = [ 403, {} ]
    load_addresses
    assert_tracked(:address_loaded, outcome: "not_available")
    assert_not_tracked(:signed_in)
  end

  test "the log gets one line of numbers: no token, no street, no phone, no id" do
    keep_token!
    logs = capture_logs { load_addresses }

    assert_includes logs, "Address load: outcome=ok count=2 skipped=0"
    [ FakeHca::ACCESS_TOKEN, "Example Street", "+15555550123", "addr_home", "Exampleville", "Pat" ].each { |secret| assert_not_includes logs, secret }
    assert_not_includes AnalyticsEvent.pluck(:props).to_json, FakeHca::ACCESS_TOKEN
  end

  test "an error from Hack Club Auth puts nothing of its answer or the token in the log" do
    keep_token!
    @fake.me = [ 500, "boom-secret-body #{FakeHca::ACCESS_TOKEN}" ]
    logs = capture_logs { load_addresses }
    assert_not_includes logs, "boom-secret-body"
    assert_not_includes logs, FakeHca::ACCESS_TOKEN
  end

  # The development fake: dev login has no real token, so the dropdown is fed from example data, only in development.
  test "the development fake answers from example data in development and never calls Hack Club Auth" do
    as_development do
      Hca::DevFake.connect!(@user)
      result = load_addresses
      assert_equal :ok, result.state
      assert_equal %w[addr_dev_home addr_dev_school], result.addresses.map(&:id)
      assert_equal "1 Example Street, Exampleville, US (primary)", result.addresses.first.option_text
    end
    assert_empty me_requests
  end

  test "DEV_FAKE_ADDRESSES says how many example addresses the development fake has: one is a player with a single saved address, none is the empty state" do
    previous = ENV["DEV_FAKE_ADDRESSES"]
    as_development do
      Hca::DevFake.connect!(@user)
      { "1" => %w[addr_dev_home], "0" => [], "2" => %w[addr_dev_home addr_dev_school], "7" => %w[addr_dev_home addr_dev_school], nil => %w[addr_dev_home addr_dev_school] }.each do |setting, ids|
        ENV["DEV_FAKE_ADDRESSES"] = setting
        assert_equal ids, Hca::DevFake.addresses.addresses.map(&:id), "DEV_FAKE_ADDRESSES=#{setting.inspect}"
      end
      ENV["DEV_FAKE_ADDRESSES"] = "0"
      assert_equal :empty, load_addresses(refresh: true).state
    end
  ensure
    ENV["DEV_FAKE_ADDRESSES"] = previous
  end

  test "outside development the fake token is refused like any other, and connecting it stores nothing" do
    assert_nil Hca::DevFake.connect!(@user)
    assert_equal 0, HcaCredential.count

    HcaCredential.capture!(@user, { token: Hca::DevFake::TOKEN, scope: "openid address" })
    assert_not Hca::DevFake.active?(Hca::DevFake::TOKEN)
    assert_equal :reauth, load_addresses.state, "Hack Club Auth answers 401 to it"
    assert_equal 0, HcaCredential.count
    as_production { assert_not Hca::DevFake.active?(Hca::DevFake::TOKEN) }
  end
end
