require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/dev_env_helper"
require_relative "../support/fake_hca"
require_relative "../support/hackatime_helper"
require_relative "../support/orders_helper"
require_relative "../support/privacy_helper"

# The stored Hack Club Auth sign-in token (HcaCredential): kept at sign-in, never allowed to break it, never in the session, a
# cookie or a log, revoked on sign-out (deleted once revoked, else kept unusable), deleted with the account, and counted by the data-deletion service.
class HcaCredentialFlowTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include HackatimeHelper # capture_logs
  include OrdersTestHelper
  include PrivacyHelper
  include DevEnvHelper

  SECRET = "idntk.sign-in-token-never-leaks-0123456789".freeze
  SECRET_REFRESH = "idnrf.refresh-never-kept-0123456789".freeze

  setup do
    @user = users(:onboarded)
    @fake = FakeHca.new(sub: @user.hca_uid)
    @issuer_before = Rails.configuration.x.hca.issuer
    Rails.configuration.x.hca.issuer = @fake.url
  end

  teardown do
    Rails.configuration.x.hca.issuer = @issuer_before
    @fake.stop
  end

  # The OmniAuth callback with the credentials Hack Club Auth's token response would give (test mode mocks everything else).
  def sign_in_with(credentials, user: @user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} }, credentials: credentials)
    post "/auth/hack_club"
    follow_redirect!
  end

  def full_credentials(**overrides)
    { token: SECRET, refresh_token: SECRET_REFRESH, id_token: "eyJ.fake.id-token", expires_in: 3600, scope: "openid profile email address" }.merge(overrides)
  end

  test "signing in keeps the access token, encrypted, and signs in" do
    sign_in_with(full_credentials)

    assert_equal @user.id, session[:user_id]
    credential = HcaCredential.find_by!(user_id: @user.id)
    assert_equal SECRET, credential.access_token
    assert_not_includes HcaCredential.connection.select_value("SELECT access_token FROM hca_credentials WHERE id = #{credential.id}"), SECRET
    assert_in_delta 1.hour.from_now.to_f, credential.expires_at.to_f, 5
  end

  test "the refresh token and the id token are not stored anywhere in the database row" do
    sign_in_with(full_credentials)
    row = HcaCredential.connection.select_rows("SELECT * FROM hca_credentials").flatten.join(" ")
    [ SECRET_REFRESH, "id-token", SECRET ].each { |secret| assert_not_includes row, secret }
  end

  test "the token is not in the session, a cookie, the response, the flash or the log" do
    logs = capture_logs { sign_in_with(full_credentials) }
    follow_redirect! while response.redirect?

    assert_not_includes session.to_h.to_json, SECRET
    assert_not_includes cookies.to_hash.values.join(" "), SECRET
    assert_not_includes response.headers.to_h.to_json, SECRET
    assert_not_includes response.body, SECRET
    assert_not_includes flash.to_h.to_json, SECRET
    [ SECRET, SECRET_REFRESH ].each { |secret| assert_not_includes logs, secret }
    assert_not_includes AnalyticsEvent.pluck(:props).to_json, SECRET
  end

  test "signing in again replaces the token" do
    sign_in_with(full_credentials)
    delete logout_path
    sign_in_with(full_credentials(token: "idntk.second-sign-in-0123456789"))
    assert_equal 1, HcaCredential.where(user_id: @user.id).count
    assert_equal "idntk.second-sign-in-0123456789", HcaCredential.find_by!(user_id: @user.id).access_token
  end

  test "a sign-in with no token (or without the address scope) still works and keeps nothing" do
    [ nil, {}, { token: "" }, full_credentials(scope: "openid profile email") ].each do |credentials|
      sign_in_with(credentials)
      assert_equal @user.id, session[:user_id], credentials.inspect
      assert_equal 0, HcaCredential.count, credentials.inspect
      delete logout_path
    end
  end

  test "sign-in still works when storing the credential fails, and the log names the error class only" do
    boom = ->(*) { raise ActiveRecord::StatementInvalid, "PG failure mentioning #{SECRET}" }
    logs = capture_logs do
      stub_method(HcaCredential, :capture!, boom) { sign_in_with(full_credentials) }
    end

    assert_equal @user.id, session[:user_id]
    assert_redirected_to dashboard_path
    assert_equal 0, HcaCredential.count
    assert_includes logs, "could not keep the Hack Club Auth credential: ActiveRecord::StatementInvalid"
    assert_not_includes logs, SECRET
  end

  test "sign-in still works when the database refuses the row (a failed statement inside the save, rolled back to its savepoint)" do
    refuse = ->(*) { HcaCredential.connection.execute("INSERT INTO hca_credentials (user_id) VALUES (#{@user.id})") }
    stub_method(HcaCredential, :find_or_initialize_by, refuse) { sign_in_with(full_credentials) }

    assert_equal @user.id, session[:user_id]
    assert_redirected_to dashboard_path
    assert_equal 0, HcaCredential.count
  end

  test "signing out revokes the token at Hack Club Auth and then deletes the dead credential" do
    sign_in_with(full_credentials(token: FakeHca::ACCESS_TOKEN))
    assert_equal 1, HcaCredential.count

    delete logout_path

    assert_redirected_to root_path
    assert_nil session[:user_id]
    assert_equal 0, HcaCredential.count
    assert_equal [ FakeHca::ACCESS_TOKEN ], @fake.revoked_tokens
    assert_equal FakeHca::CLIENT_ID, @fake.requests_for("POST", "/oauth/revoke").first.form["client_id"]
  end

  test "signing out works with no credential, and when Hack Club Auth is unreachable the credential stays but can never be used" do
    sign_in_with(nil)
    delete logout_path
    assert_redirected_to root_path
    assert_empty @fake.requests_for("POST", "/oauth/revoke")

    sign_in_with(full_credentials)
    @fake.stop
    delete logout_path
    assert_redirected_to root_path
    assert_nil session[:user_id]
    credential = HcaCredential.find_by!(user_id: @user.id)
    assert_predicate credential, :needs_reauth?
    assert_not credential.usable?, "not revoked, so it is kept, but it is never used again"
  end

  test "a credential left unusable by a sign-out is replaced, usable, by the next sign-in" do
    sign_in_with(full_credentials)
    @fake.stop
    delete logout_path
    sign_in_with(full_credentials(token: "idntk.after-sign-out-0123456789"))
    credential = HcaCredential.find_by!(user_id: @user.id)
    assert credential.usable?
    assert_equal "idntk.after-sign-out-0123456789", credential.access_token
  end

  test "signing out when nobody is signed in is harmless" do
    delete logout_path
    assert_redirected_to root_path
    assert_empty @fake.requests_for("POST", "/oauth/revoke")
  end

  test "signing out revokes only that person's token" do
    other = HcaCredential.capture!(users(:new_user), { token: "idntk.someone-else-0123456789" })
    sign_in_with(full_credentials(token: FakeHca::ACCESS_TOKEN))
    delete logout_path
    assert_equal [ FakeHca::ACCESS_TOKEN ], @fake.revoked_tokens
    assert HcaCredential.exists?(other.id)
  end

  test "a sign-out never logs the token either" do
    sign_in_with(full_credentials(token: FakeHca::ACCESS_TOKEN))
    logs = capture_logs { delete logout_path }
    assert_not_includes logs, FakeHca::ACCESS_TOKEN
  end

  test "dev login stores the fake development token only in development, and signing out never sends it to Hack Club Auth" do
    post "/dev_login"
    assert_response :not_found
    assert_equal 0, HcaCredential.count

    as_development do
      post "/dev_login"
      credential = HcaCredential.find_by!(user: User.find_by!(hca_uid: "dev-user"))
      assert_equal Hca::DevFake::TOKEN, credential.access_token
      delete logout_path
    end
    assert_not HcaCredential.find_by!(user: User.find_by!(hca_uid: "dev-user")).usable?, "never revoked, so kept but unusable"
    assert_empty @fake.requests_for("POST", "/oauth/revoke")
  end

  test "the rule for the endpoint: a per-person limit on GET /shop/addresses from config, not shared with another person or another path" do
    assert_equal 30, Orders::Config.current.address_loads_per_10_minutes
    freeze_throttle_window
    Rack::Attack.enabled = true
    Rack::Attack.cache.store.clear
    with_orders_config(address_loads_per_10_minutes: 3) do
      sign_in_with(nil)
      3.times do
        get "/shop/addresses", params: { purpose: "sticker" }
        assert_not_equal 429, response.status
      end
      get "/shop/addresses", params: { purpose: "sticker" }
      assert_response :too_many_requests
      get "/shop/addresses.json"
      assert_response :too_many_requests, "a format suffix does not get around it"

      get "/shop"
      assert_not_equal 429, response.status

      delete logout_path
      sign_in_with(nil, user: users(:new_user))
      get "/shop/addresses", params: { purpose: "sticker" }
      assert_not_equal 429, response.status, "another person has their own allowance"
    end
  ensure
    Rack::Attack.cache.store.clear
    Rack::Attack.enabled = false
  end

  # The data-deletion service (yeet).
  def call_yeet(action, dry_run: false)
    claims = privacy_claims(action: action, dry_run: dry_run, subject: privacy_subject(emails: [], slack_id: nil, identity_id: @user.hca_uid))
    privacy_call(action, privacy_token(claims))
    assert_response :ok
    response.parsed_body
  end

  test "the dry run and the export count hca_credentials and touch nothing; the real run revokes the token and deletes the row; others stay" do
    install_privacy_jwks
    HcaCredential.capture!(@user, { token: FakeHca::ACCESS_TOKEN })
    bystander = HcaCredential.capture!(users(:new_user), { token: "idntk.bystander-0123456789" })

    dry = call_yeet("delete", dry_run: true)
    export = call_yeet("export")
    assert_equal 1, dry.dig("deleted", "hca_credentials")
    assert_equal dry["deleted"], export["deleted"]
    assert_equal 1, HcaCredential.where(user_id: @user.id).count, "a dry run and an export delete nothing"
    assert_empty @fake.revoked_tokens, "and revoke nothing"

    real = call_yeet("delete")
    assert_equal dry["deleted"], real["deleted"]
    assert_equal 0, HcaCredential.where(user_id: @user.id).count
    assert_equal [ FakeHca::ACCESS_TOKEN ], @fake.revoked_tokens
    assert HcaCredential.exists?(bystander.id)
    [ dry, export, real ].each { |body| assert_not_includes body.to_json, FakeHca::ACCESS_TOKEN }
  ensure
    uninstall_privacy_jwks
  end

  test "Hack Club Auth being down never blocks an account deletion" do
    install_privacy_jwks
    HcaCredential.capture!(@user, { token: FakeHca::ACCESS_TOKEN })
    @fake.stop

    real = call_yeet("delete")

    assert_equal 1, real.dig("deleted", "hca_credentials")
    assert_not User.exists?(@user.id)
    assert_equal 0, HcaCredential.where(user_id: @user.id).count
  ensure
    uninstall_privacy_jwks
  end

  test "a token that cannot be read never blocks an account deletion" do
    install_privacy_jwks
    credential = HcaCredential.capture!(@user, { token: FakeHca::ACCESS_TOKEN })
    HcaCredential.connection.execute("UPDATE hca_credentials SET access_token = '{\"p\":\"garbage\",\"h\":{}}' WHERE id = #{credential.id}")

    real = call_yeet("delete")

    assert_equal 1, real.dig("deleted", "hca_credentials")
    assert_not User.exists?(@user.id)
    assert_empty @fake.revoked_tokens
  ensure
    uninstall_privacy_jwks
  end

  test "the deletion's log and response never hold the token" do
    install_privacy_jwks
    HcaCredential.capture!(@user, { token: FakeHca::ACCESS_TOKEN })
    logs = capture_logs { call_yeet("delete") }
    assert_not_includes logs, FakeHca::ACCESS_TOKEN
    assert_not_includes response.body, FakeHca::ACCESS_TOKEN
  ensure
    uninstall_privacy_jwks
  end
end
