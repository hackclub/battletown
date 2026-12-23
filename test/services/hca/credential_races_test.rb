require "test_helper"
require_relative "../../support/shop_helper"
require_relative "../../support/hackatime_helper"

# Races around the stored Hack Club Auth credential and the address offer, found while verifying stage A1: a lookup that is slow
# must never undo what a faster request did to the same person's rows.
class Hca::CredentialRacesTest < ActiveSupport::TestCase
  include ShopTestHelper
  include HackatimeHelper # capture_logs

  DRAFT = "0123456789abcdef0123456789abcdef".freeze
  PARAMS = { "purpose" => "checkout", "item" => "tshirt", "draft" => DRAFT }.freeze
  ONE_ADDRESS = { identity: { addresses: [ { id: "addr_one", first_name: "Ada", last_name: "Lovelace", line_1: "1 Example Street", city: "Exampleville",
                                             country: "US", primary: true } ] } }.to_json.freeze

  # A Hack Club Auth client whose answer is decided by a block that can do other work first, like a second request would.
  class SlowHttp
    def initialize(&block) = @block = block
    def get(_path, token:) = @block.call(token)
  end

  setup { @user = users(:onboarded) }

  test "a 401 for an old token does not delete the credential a newer sign-in stored while it was waiting" do
    HcaCredential.capture!(@user, { token: "idntk.old-token-0123456789", scope: "openid address", expires_in: 3600 })
    http = SlowHttp.new do |token|
      assert_equal "idntk.old-token-0123456789", token
      HcaCredential.capture!(@user, { token: "idntk.new-token-0123456789", scope: "openid address", expires_in: 3600 }, now: Time.current + 1.second)
      Hca::Http::Response.new(status: 401, body: "")
    end

    result = Orders::AddressOffers.call(user: @user, params: PARAMS, http: http)

    assert_equal :reauth, result.state
    assert_equal "idntk.new-token-0123456789", HcaCredential.find_by(user_id: @user.id)&.token_or_nil, "the fresh sign-in's token survives"
  end

  test "a 401 for the token still stored deletes it" do
    HcaCredential.capture!(@user, { token: "idntk.dead-token-0123456789", scope: "openid address", expires_in: 3600 })

    result = Orders::AddressOffers.call(user: @user, params: PARAMS, http: SlowHttp.new { |_token| Hca::Http::Response.new(status: 401, body: "") })

    assert_equal :reauth, result.state
    assert_equal 0, HcaCredential.count
  end

  test "two lookups for one checkout that both reach the insert: the loser does not crash, it uses the winner's list" do
    HcaCredential.capture!(@user, { token: "idntk.token-0123456789", scope: "openid address", expires_in: 3600 })
    http = SlowHttp.new { |_token| Hca::Http::Response.new(status: 200, body: ONE_ADDRESS) }
    winner = Hca::Me::Result.new(addresses: [ Hca::Address.from_hca(JSON.parse(ONE_ADDRESS)["identity"]["addresses"].first) ], skipped: 0)
    real_store = AddressOffer.method(:store!)
    # The other request's insert lands between this one's delete and its insert: the unique index refuses ours.
    store = lambda do |**args|
      real_store.call(**args.merge(result: winner))
      raise ActiveRecord::RecordNotUnique, "duplicate key value violates unique constraint"
    end

    result = nil
    stub_method(AddressOffer, :store!, store) do
      assert_nothing_raised { result = Orders::AddressOffers.call(user: @user, params: PARAMS, http: http, refresh: true) }
    end

    assert_equal :ok, result.state
    assert_equal %w[addr_one], result.addresses.map(&:id)
    assert_equal result.offer, AddressOffer.live_for(@user, DRAFT)
    assert_equal 1, AddressOffer.where(user_id: @user.id, draft_key: DRAFT).count
  end
end
