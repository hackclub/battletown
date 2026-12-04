module Hca
  # Development only: lets `/dev_login` (which has no real Hack Club Auth sign-in, so no token) load shipping addresses at checkout
  # without a Hack Club Auth app. It stores a clearly fake token, and Orders::AddressOffers answers a lookup made with that token
  # from the example data below instead of calling Hack Club Auth. Every entry point checks Rails.env.development?, so in
  # production and test the fake token is just a token Hack Club Auth would refuse (a 401, so the row is deleted). Example data only:
  # nothing here is a real person, street or number.
  module DevFake
    TOKEN = "dev-fake-hca-token".freeze
    ADDRESSES = [
      { "id" => "addr_dev_home", "first_name" => "Dev", "last_name" => "User", "line_1" => "1 Example Street", "city" => "Exampleville", "state" => "EX",
        "postal_code" => "00000", "country" => "US", "phone_number" => "+15555550123", "primary" => true },
      { "id" => "addr_dev_school", "first_name" => "Dev", "last_name" => "User", "line_1" => "2 Sample Road", "line_2" => "Room 4", "city" => "Sampletown",
        "postal_code" => "AB1 2CD", "country" => "GB", "phone_number" => "+15555550124", "primary" => false }
    ].freeze

    module_function

    # Is this token the fake one, in an environment where the fake is allowed to answer?
    def active?(token) = Rails.env.development? && token?(token)

    # Is this the fake token (whatever the environment)? Used to never send it to Hack Club Auth to be revoked.
    def token?(token) = token == TOKEN

    # Stores the fake credential for a dev login. Returns nil outside development.
    def connect!(user)
      return nil unless Rails.env.development?

      HcaCredential.capture!(user, { token: TOKEN, scope: "openid address", expires_in: 1.day.to_i })
    end

    HACKATIME_TOKEN = "dev-fake-hackatime-token".freeze

    # Gives a dev login a fake Hackatime link, so the sign-in chain never sends it on to the real Hackatime OAuth (which hangs with no
    # credentials). A real link (or one with another token) is left alone; the fake one is reset to working each login. Development only.
    def connect_hackatime!(user)
      return nil unless Rails.env.development?

      connection = user.hackatime_connection || HackatimeConnection.new(user: user)
      return connection unless connection.new_record? || connection.access_token == HACKATIME_TOKEN

      connection.update!(hackatime_uid: "99#{user.id}", access_token: HACKATIME_TOKEN, scopes: HackatimeConnection::REQUIRED_SCOPES.join(" "),
                         connected_at: connection.connected_at || Time.current, expires_at: 1.day.from_now, needs_reconnect: false, last_error_code: nil)
      connection
    end

    # DEV_FAKE_ADDRESSES=0, 1 or 2 (development only) says how many of the example addresses a dev login has: one reproduces the player with
    # a single saved address, none the "No address saved" state. Unset (or anything else), both.
    def addresses
      count = ENV["DEV_FAKE_ADDRESSES"].to_s.match?(/\A[0-2]\z/) ? ENV["DEV_FAKE_ADDRESSES"].to_i : ADDRESSES.size
      list = ADDRESSES.first(count).filter_map { |entry| Address.from_hca(entry) }
      Me::Result.new(addresses: list.sort_by { |address| address.primary ? 0 : 1 }, skipped: 0)
    end
  end
end
