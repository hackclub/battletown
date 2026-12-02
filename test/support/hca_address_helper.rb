require_relative "fake_hca"
require_relative "shop_helper"

# Drives the checkout's address card in integration tests: signing in with a Hack Club Auth access token (which the sign-in keeps as an
# HcaCredential), a fake Hack Club Auth over a real local socket for GET /api/v1/me, and GET /shop/addresses (the frame's content).
# Nothing here reaches the network.
module HcaAddressHelper
  include ShopTestHelper

  # Starts a fake Hack Club Auth for `user` (its ID tokens carry the user's Hack Club Auth id unless `sub` says otherwise) and points the app at it.
  def start_fake_hca(user, sub: user.hca_uid)
    @fake_hca = FakeHca.new(sub: sub)
    @hca_before = [ Rails.configuration.x.hca.issuer, SWD.url_builder, SWD.cache ]
    Rails.configuration.x.hca.issuer = @fake_hca.url
    SWD.url_builder = URI::HTTP
    SWD.cache = HcaDiscoveryCache.new
    @fake_hca
  end

  def stop_fake_hca
    return unless @fake_hca

    Rails.configuration.x.hca.issuer, SWD.url_builder, SWD.cache = @hca_before
    @fake_hca.stop
    @fake_hca = nil
  end

  # Signs the user in through the sign-in provider's test mode (no request to the fake). With `token:` the sign-in carries the access token
  # Hack Club Auth would return, so the real sign-in code keeps it; without one, the person signs in with nothing to read addresses with.
  def sign_in_for_address(user, token: FakeHca::ACCESS_TOKEN, scope: "openid profile email address")
    OmniAuth.config.test_mode = true
    credentials = token ? { token: token, refresh_token: FakeHca::REFRESH_TOKEN, expires_in: 3600, scope: scope } : nil
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} }, credentials: credentials)
    post "/auth/hack_club"
    follow_redirect!
    OmniAuth.config.test_mode = false
  end

  # The card's content for a checkout, as the lazy frame asks for it (a Turbo-Frame request).
  def get_address_card(params = {}, **options)
    get shop_addresses_path(params.merge(options)), headers: { "Turbo-Frame" => "address-card" }
  end

  def checkout_params(prize_key = "tshirt", draft: SecureRandom.hex(16)) = { purpose: "checkout", item: prize_key, draft: draft }

  def log_in_checkout_user!(user, coins: 200)
    verified!(user)
    user.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4)
    give_coins(user, coins)
  end
end
