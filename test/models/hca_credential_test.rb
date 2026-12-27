require "test_helper"
require "rake"

# The sign-in access token kept for the checkout's address lookup: access token only, encrypted at rest, never past 30 days.
class HcaCredentialTest < ActiveSupport::TestCase
  TOKEN = "idntk.model-test-access-token-0123456789".freeze

  setup { @user = users(:onboarded) }

  def raw_token(credential) = HcaCredential.connection.select_value("SELECT access_token FROM hca_credentials WHERE id = #{credential.id}")

  test "keeps the access token of a sign-in, with its scopes and a connected time" do
    now = Time.utc(2026, 12, 1, 12)
    credential = HcaCredential.capture!(@user, { token: TOKEN, expires_in: 3600, scope: "openid profile email address" }, now: now)

    assert_equal TOKEN, credential.reload.access_token
    assert_equal "openid profile email address", credential.scopes
    assert_equal now, credential.connected_at
    assert_equal now + 1.hour, credential.expires_at
    assert_not credential.needs_reauth
    assert_nil credential.last_used_at
  end

  test "the token is encrypted at rest: the raw column is not the token" do
    credential = HcaCredential.capture!(@user, { token: TOKEN, scope: "openid address" })

    assert_not_includes raw_token(credential), TOKEN
    assert_includes raw_token(credential), "\"p\"" # Active Record encryption's JSON payload
    assert_equal TOKEN, HcaCredential.find(credential.id).access_token
  end

  test "the token never shows up in inspect or serialisation of the record" do
    credential = HcaCredential.capture!(@user, { token: TOKEN })
    assert_not_includes credential.inspect, TOKEN
    assert_not_includes credential.to_json, TOKEN
    assert_not_includes credential.as_json.to_s, TOKEN
    assert_not_includes @user.as_json(include: :hca_credential).to_s, TOKEN
  end

  test "only the access token is stored: a refresh token and an id token in the sign-in credentials are ignored" do
    credential = HcaCredential.capture!(@user, { token: TOKEN, refresh_token: "idnrf.refresh-must-not-be-kept", id_token: "eyJ.id.token-must-not-be-kept", expires_in: 3600 })

    assert_equal TOKEN, credential.access_token
    stored = HcaCredential.connection.select_rows("SELECT * FROM hca_credentials").flatten.join(" ")
    assert_not_includes stored, "refresh-must-not-be-kept"
    assert_not_includes stored, "id.token-must-not-be-kept"
    assert_not_includes HcaCredential.column_names.join(" "), "refresh"
  end

  test "it is never kept past 30 days, whatever Hack Club Auth says (six months here)" do
    now = Time.utc(2026, 12, 1)
    credential = HcaCredential.capture!(@user, { token: TOKEN, expires_in: 180.days.to_i }, now: now)
    assert_equal now + 30.days, credential.expires_at
  end

  test "a missing or zero lifetime means the 30 day cap, not forever" do
    now = Time.utc(2026, 12, 1)
    [ {}, { expires_in: 0 }, { expires_in: nil }, { expires_in: "soon" } ].each do |extra|
      credential = HcaCredential.capture!(@user, { token: TOKEN }.merge(extra), now: now)
      assert_equal now + 30.days, credential.expires_at, extra.inspect
    end
  end

  test "nothing is kept when there is no access token" do
    [ nil, {}, { token: nil }, { token: "" }, { token: 12 }, { refresh_token: "only-a-refresh-token" } ].each do |credentials|
      assert_nil HcaCredential.capture!(@user, credentials), credentials.inspect
    end
    assert_equal 0, HcaCredential.count
  end

  test "nothing is kept when the reported scopes do not include address, but an unreported scope list is accepted" do
    assert_nil HcaCredential.capture!(@user, { token: TOKEN, scope: "openid profile email" })
    assert_equal 0, HcaCredential.count
    assert HcaCredential.capture!(@user, { token: TOKEN })
    assert_equal 1, HcaCredential.count
  end

  test "a sign-in that grants nothing worth keeping also removes the older credential: an old token does not outlive its grant" do
    [ { token: nil }, { token: TOKEN, scope: "openid profile" }, { token: "x" * 1001, scope: "openid address" } ].each do |credentials|
      HcaCredential.capture!(@user, { token: TOKEN, scope: "openid address" })

      assert_nil HcaCredential.capture!(@user, credentials), credentials.inspect
      assert_equal 0, HcaCredential.where(user_id: @user.id).count, credentials.inspect
    end
    other = HcaCredential.capture!(users(:new_user), { token: TOKEN, scope: "openid address" })
    HcaCredential.capture!(@user, {})
    assert HcaCredential.exists?(other.id), "somebody else's credential stays"
  end

  test "an unusable token (far too long) is refused, not stored and not raised" do
    assert_nil HcaCredential.capture!(@user, { token: "x" * 1001 })
    assert_equal 0, HcaCredential.count
  end

  test "signing in again replaces the old credential (one per person) and clears the sign-in-again mark" do
    first = HcaCredential.capture!(@user, { token: TOKEN })
    first.update_columns(needs_reauth: true, last_used_at: Time.current)

    second = HcaCredential.capture!(@user, { token: "idntk.the-next-one-0123456789" })

    assert_equal first.id, second.id
    assert_equal 1, HcaCredential.where(user_id: @user.id).count
    assert_equal "idntk.the-next-one-0123456789", second.reload.access_token
    assert_not second.needs_reauth
    assert_nil second.last_used_at
  end

  test "usable? is false when it has expired or is marked for sign-in again" do
    credential = HcaCredential.capture!(@user, { token: TOKEN, expires_in: 60 })
    assert credential.usable?
    assert_not credential.usable?(now: 2.minutes.from_now)
    credential.needs_reauth = true
    assert_not credential.usable?
  end

  test "an expired credential is not deleted; it stays, unusable, and hca:purge_credentials deletes nothing" do
    expired = HcaCredential.capture!(users(:new_user), { token: TOKEN, expires_in: 60 })
    live = HcaCredential.capture!(@user, { token: TOKEN, expires_in: 3600 })
    assert_not_respond_to HcaCredential, :purge_expired
    travel_to 10.minutes.from_now do
      Rake::Task.clear
      Rails.application.load_tasks
      assert_no_difference -> { HcaCredential.count } do
        assert_output(/is off.*nothing was deleted/) { Rake::Task["hca:purge_credentials"].invoke }
      end
      assert_not expired.reload.usable?
      assert live.reload.usable?
    end
    assert_not_includes JobSchedule.jobs.keys, "hca:purge_credentials"
  end

  test "the credential goes when its person does (the database cascades)" do
    HcaCredential.capture!(@user, { token: TOKEN })
    assert_difference "HcaCredential.count", -1 do
      User.where(id: @user.id).delete_all
    end
  end

  test "a token that cannot be decrypted reads as nil, not as an error" do
    credential = HcaCredential.capture!(@user, { token: TOKEN })
    HcaCredential.connection.execute("UPDATE hca_credentials SET access_token = '{\"p\":\"garbage\",\"h\":{}}' WHERE id = #{credential.id}")
    assert_nil HcaCredential.find(credential.id).token_or_nil
    assert_empty HcaCredential.tokens_for(@user.id)
  end
end
