require "test_helper"
require "ostruct"

# The landing page's email box: the address is stored as a lead, prefills Hack Club Auth as login_hint, and is marked converted when that address signs in.
class SignupLeadsTest < ActionDispatch::IntegrationTest
  setup { OmniAuth.config.test_mode = true }

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "a valid email is stored lower case, kept for the sign-in prefill, and the person carries on to onboarding" do
    assert_difference -> { SignupLead.count }, 1 do
      post "/signup_leads", params: { email: "  Ada.Lovelace@Example.COM " }
    end
    assert_redirected_to "/onboarding"
    lead = SignupLead.find_by!(email: "ada.lovelace@example.com")
    assert_equal "landing_hero", lead.source
    assert_nil lead.converted_at
    assert_nil lead.user_id
    assert lead.first_seen_at && lead.last_seen_at
  end

  test "the same address twice is one lead with a refreshed last_seen_at" do
    post "/signup_leads", params: { email: "ada@example.com" }
    first = SignupLead.find_by!(email: "ada@example.com")
    travel 2.hours do
      assert_no_difference -> { SignupLead.count } do
        post "/signup_leads", params: { email: "ADA@example.com" }
      end
    end
    again = first.reload
    assert again.last_seen_at > again.first_seen_at
  end

  test "an invalid email is not stored and the person still carries on" do
    [ "", "not-an-email", "a@b", "x" * 300 + "@example.com" ].each do |bad|
      assert_no_difference -> { SignupLead.count } do
        post "/signup_leads", params: { email: bad }
      end
      assert_redirected_to "/onboarding"
    end
  end

  test "the Hack Club authorize request carries login_hint from the typed email or an explicit param, and nothing for a bad one" do
    strategy = Struct.new(:options).new(OpenStruct.new(extra_authorize_params: {}))
    env = Rack::MockRequest.env_for("/auth/hack_club", method: "POST")
    env["omniauth.strategy"] = strategy
    env["rack.session"] = { "signup_email" => "ada@example.com" }
    SignupLead.apply_login_hint(env)
    assert_equal({ login_hint: "ada@example.com" }, strategy.options.extra_authorize_params)

    strategy.options.extra_authorize_params = {}
    env["rack.session"] = {}
    env = Rack::MockRequest.env_for("/auth/hack_club?login_hint=Grace%40Example.com", method: "POST").merge("omniauth.strategy" => strategy, "rack.session" => {})
    SignupLead.apply_login_hint(env)
    assert_equal({ login_hint: "grace@example.com" }, strategy.options.extra_authorize_params)

    strategy.options.extra_authorize_params = {}
    env = Rack::MockRequest.env_for("/auth/hack_club?login_hint=%3Cscript%3E", method: "POST").merge("omniauth.strategy" => strategy, "rack.session" => { "signup_email" => "bad" })
    SignupLead.apply_login_hint(env)
    assert_equal({}, strategy.options.extra_authorize_params)
  end

  test "the real OpenID strategy puts the hint in the authorize URL" do
    strategy = OmniAuth::Strategies::OpenIDConnect.new(nil, name: :hack_club, discovery: false, response_type: :code, scope: %i[openid email], pkce: true,
      client_options: { identifier: "id", secret: "s", redirect_uri: "https://example.test/auth/hack_club/callback", host: "auth.example.test", scheme: "https",
                        authorization_endpoint: "/oauth/authorize", token_endpoint: "/oauth/token" })
    env = Rack::MockRequest.env_for("/auth/hack_club", method: "POST")
    env["rack.session"] = { "signup_email" => "ada@example.com" }
    env["omniauth.strategy"] = strategy
    strategy.instance_variable_set(:@env, env)
    SignupLead.apply_login_hint(env)
    url = strategy.send(:authorize_uri)
    assert_includes url, "login_hint=ada%40example.com"
  end

  test "finishing sign-in marks the matching lead converted" do
    user = users(:new_user)
    lead = SignupLead.capture(user.email)
    other = SignupLead.capture("someone-else@example.com")
    SignupLead.mark_converted(user)
    assert lead.reload.converted_at
    assert_equal user.id, lead.user_id
    assert_nil other.reload.converted_at
  end

  test "the sign-in callback converts the lead for the typed address even when the account email differs" do
    post "/signup_leads", params: { email: "typed@example.com" }
    user = users(:new_user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
    assert SignupLead.find_by!(email: "typed@example.com").converted_at
  end
end
