require "test_helper"
require "open3"

# The address card's configuration: no second sign-in provider (the old round trip is gone), the rule that production only talks to Hack
# Club Auth over https (the stored sign-in token travels to it), and what is and is not stored.
class HcaAddressConfigTest < ActiveSupport::TestCase
  KEYS = {
    "ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY" => "prod-like-primary-key-0000000000000",
    "ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY" => "prod-like-deterministic-key-00000000",
    "ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT" => "prod-like-key-derivation-salt-0000"
  }.freeze

  def boot_production(env = {})
    full_env = { "RAILS_ENV" => "production", "SECRET_KEY_BASE" => "k" * 64, "SECRET_KEY_BASE_DUMMY" => nil, "APP_HOST" => nil, "APP_URL" => nil,
                 "DATABASE_URL" => nil, "CACHE_DATABASE_URL" => nil, "HACKATIME_URL" => nil, "HCA_ISSUER" => nil }.merge(KEYS).merge(env)
    Open3.capture2e(full_env, Rails.root.join("bin/rails").to_s, "runner", "puts :booted", chdir: Rails.root.to_s)
  end

  test "production refuses an http Hack Club Auth issuer" do
    out, status = boot_production("HCA_ISSUER" => "http://auth.example")
    assert_not status.success?
    assert_includes out, "HCA_ISSUER must be an https URL"
  end

  test "production boots with the default issuer" do
    out, status = boot_production
    assert status.success?, out
  end

  test "there is no address sign-in provider any more: no strategy, no scopes or redirect settings, no route, no controller" do
    assert_not defined?(OmniAuth::Strategies::HackClubAddress)
    assert_not Rails.configuration.x.hca.key?(:address_scopes)
    assert_not Rails.configuration.x.hca.key?(:address_redirect_uri)
    assert_not OmniAuth::Strategies.constants.include?(:HackClubAddress)
    assert_not Rails.root.join("lib/omniauth/strategies/hack_club_address.rb").exist?
    assert_not Object.const_defined?(:AddressCallbacksController)
    assert_raises(ActionController::RoutingError) { Rails.application.routes.recognize_path("/auth/hack_club_address/callback") }
    assert_not Rails.application.config.middleware.to_a.flat_map { |m| m.args.to_s }.join.include?("hack_club_address")
  end

  test "the one place that sends someone to look at their addresses is the portal link in the card; its address is configurable" do
    assert_equal "https://auth.hackclub.com/portal/address", Rails.configuration.x.hca.address_portal_url
  end

  test "sign-in asks only for what it uses: the address scope stays (time zone default), phone and birthdate are not requested" do
    source = Rails.root.join("config/initializers/omniauth.rb").read
    assert_includes source, "scope: %i[openid profile email name address verification_status slack_id basic_info]"
    assert_no_match(/scope: %i\[[^\]]*(phone|birthdate)/, source)
  end

  test "the sign-in callback is the only Hack Club Auth callback, and the address card is a signed-in GET route" do
    assert_equal({ controller: "sessions", action: "create", provider: "hack_club" }, Rails.application.routes.recognize_path("/auth/hack_club/callback"))
    assert_equal({ controller: "shop_addresses", action: "show" }, Rails.application.routes.recognize_path("/shop/addresses"))
    assert_raises(ActionController::RoutingError) { Rails.application.routes.recognize_path("/shop/addresses", method: :post) }
  end

  test "the only token columns are the Hackatime connection's and hca_credentials.access_token: no Hack Club Auth refresh token or id token is stored" do
    token_columns = ActiveRecord::Base.connection.tables.flat_map do |table|
      ActiveRecord::Base.connection.columns(table).map(&:name).grep(/token/).map { |column| "#{table}.#{column}" }
    end
    assert_equal %w[github_connections.access_token hackatime_connections.access_token hackatime_connections.refresh_token hca_credentials.access_token],
                 (token_columns - %w[teams.invite_token team_join_requests.token admin_tokens.token_digest dm_sends.token]).sort # team invite and join request tokens, and the SHA-256 of a staff admin MCP token, are not Hack Club Auth tokens; dm_sends.token is the random credential of an engine DM's tracked links
  end

  test "the Hack Club Auth access token is encrypted at rest, cascades from the user and has no refresh or id token beside it" do
    assert_includes HcaCredential.encrypted_attributes.to_a, :access_token
    assert_equal %w[access_token connected_at created_at expires_at id last_used_at needs_reauth scopes updated_at user_id], HcaCredential.column_names.sort
    key = ActiveRecord::Base.connection.foreign_keys("hca_credentials").find { |fk| fk.to_table == "users" }
    assert_equal :cascade, key.on_delete
    assert ActiveRecord::Base.connection.indexes("hca_credentials").any? { |index| index.unique && index.columns == [ "user_id" ] }
  end

  test "a credential is never kept past 30 days, and token parameters stay filtered from the logs" do
    assert_equal 30.days, HcaCredential::MAX_LIFETIME
    filtered = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters).filter("access_token" => "idntk.secret", "token" => "idntk.secret", "refresh_token" => "idnrf.secret")
    assert_equal %w[[FILTERED]] * 3, filtered.values
  end
end
