require "test_helper"
require_relative "../support/unified_airtable_helper"

# A sign-in leaves a fresh Hack Club Auth token, so the player's approved ships that were waiting for one become due at once; and nothing about the
# push can break a sign-in.
class UnifiedSigninTest < ActionDispatch::IntegrationTest
  include UnifiedAirtableHelper

  setup { OmniAuth.config.test_mode = true }

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_with_token(user)
    credentials = { token: FakeHca::ACCESS_TOKEN, expires_in: 3600, scope: "openid profile email name address verification_status slack_id basic_info" }
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} }, credentials: credentials)
    post "/auth/hack_club"
    follow_redirect!
  end

  test "signing in makes the player's waiting ships due now and nudges the push; other players' stay as they were" do
    user = unified_player(credential: false)
    mine = approved_ship(user, status: "awaiting_signin", awaiting_since: 2.days.ago, next_attempt_at: 1.day.from_now, last_error_code: "no_credential")
    theirs = approved_ship(status: "awaiting_signin", awaiting_since: 2.days.ago, next_attempt_at: 1.day.from_now, last_error_code: "no_credential")

    with_unified_flag { sign_in_with_token(user) }

    assert HcaCredential.exists?(user_id: user.id)
    assert_operator UnifiedAirtablePush.find_by!(ship: mine).next_attempt_at, :<=, Time.current
    assert_operator UnifiedAirtablePush.find_by!(ship: theirs).next_attempt_at, :>, Time.current
    assert_enqueued_jobs 1, only: UnifiedYsws::PushJob
  end

  test "with the flag off a sign-in changes nothing; and a failing push never breaks a sign-in" do
    user = unified_player(credential: false)
    ship = approved_ship(user, status: "awaiting_signin", awaiting_since: 2.days.ago, next_attempt_at: 1.day.from_now, last_error_code: "no_credential")

    sign_in_with_token(user)
    assert_operator UnifiedAirtablePush.find_by!(ship: ship).next_attempt_at, :>, Time.current

    delete logout_path
    with_unified_flag do
      stub_method(UnifiedAirtablePush, :where, ->(*) { raise ActiveRecord::StatementInvalid, "boom" }) { sign_in_with_token(user) }
    end
    assert_includes [ 200, 302 ], response.status, "signed in, not an error page"
    assert HcaCredential.exists?(user_id: user.id)
  end
end
