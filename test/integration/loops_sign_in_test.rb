require "test_helper"

# A sign-in through Hack Club Auth stamps the player's last sign-in (a Loops property, Loops::UserSync) and makes them due for the next sync.
class LoopsSignInTest < ActionDispatch::IntegrationTest
  setup { OmniAuth.config.test_mode = true }

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "signing in stamps last_signed_in_at and puts the player first in the Loops sync" do
    user = users(:onboarded)
    user.update_columns(last_signed_in_at: nil, loops_synced_at: Time.utc(2026, 12, 11, 8))
    # The claims carry what they already hold, so nothing else about them changes: only the sign-in itself can make them due.
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid,
                                                                   extra: { raw_info: { "email" => user.email, "name" => user.display_name } })

    travel_to Time.utc(2026, 12, 11, 15) do
      post "/auth/hack_club"
      follow_redirect!
    end

    assert_equal Time.utc(2026, 12, 11, 15), user.reload.last_signed_in_at
    assert_nil user.loops_synced_at
  end

  test "signing in keeps their first and last name from Hack Club Auth, and a thin sign-in never erases them" do
    user = users(:onboarded)
    user.update_columns(first_name: nil, last_name: nil, loops_synced_at: Time.utc(2026, 12, 11, 8))

    sign_in_with({ "given_name" => "  Pat  ", "family_name" => "Example\nJr" })
    assert_equal [ "Pat", "Example Jr" ], [ user.reload.first_name, user.last_name ]
    assert_nil user.loops_synced_at

    sign_in_with({ "given_name" => "", "family_name" => 7 }) # blank, or not text: what we have stays
    assert_equal [ "Pat", "Example Jr" ], [ user.reload.first_name, user.last_name ]

    sign_in_with({ "given_name" => "Patricia", "family_name" => "Example" }) # a name changed on Hack Club Auth follows
    assert_equal [ "Patricia", "Example" ], [ user.reload.first_name, user.last_name ]
  end

  test "a name too long for the column is cut, not refused, so it never blocks a sign-in" do
    user = users(:onboarded)

    sign_in_with({ "given_name" => "P" * 300, "family_name" => "E" * 300 })

    assert_equal [ 100, 100 ], [ user.reload.first_name.size, user.last_name.size ]
  end

  test "a new player's first sign-in is stamped too" do
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: "ident!brandnew#{SecureRandom.hex(3)}", extra: { raw_info: {} })

    travel_to Time.utc(2026, 12, 11, 15) do
      post "/auth/hack_club"
      follow_redirect!
    end

    assert_equal Time.utc(2026, 12, 11, 15), User.order(:id).last.last_signed_in_at
  end

  private

  def sign_in_with(claims, user: users(:onboarded))
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: claims })
    post "/auth/hack_club"
    follow_redirect!
  end
end
