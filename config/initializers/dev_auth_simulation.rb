# Development only, and only when this machine has no Hack Club Auth credentials: sign-in and the Hackatime link are simulated with
# OmniAuth's test mode, so the whole first-run flow can be walked as a brand-new person (Armand, 2026-11-30: "you can simulate it").
# Every press of a sign-in button makes a NEW person (a fresh Hack Club id and Hackatime id), and the real callbacks
# (SessionsController#create, HackatimeConnectionsController#create) run on the simulated answer, so nothing else is faked.
Rails.application.config.after_initialize do
  next unless Rails.env.development?

  hca_id = ENV["HCA_CLIENT_ID"].presence || Rails.application.credentials.dig(:hca, :client_id)
  next if hca_id.present? || ENV["DEV_REAL_AUTH"].present?

  OmniAuth.config.test_mode = true
  OmniAuth.config.before_request_phase = lambda do |env|
    provider = env["PATH_INFO"].to_s.split("/")[2]
    case provider
    when "hack_club"
      n = SecureRandom.random_number(10_000)
      OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(
        provider: "hack_club", uid: "sim-#{SecureRandom.hex(6)}",
        extra: { raw_info: { "name" => "New Tester #{n}", "email" => "new-tester-#{n}@example.com",
                             "verification_status" => "verified", "ysws_eligible" => true } }
      )
    when "hackatime"
      OmniAuth.config.mock_auth[:hackatime] = OmniAuth::AuthHash.new(
        provider: "hackatime", uid: SecureRandom.random_number(10**9).to_s,
        credentials: { token: "sim-#{SecureRandom.hex(16)}", refresh_token: nil, scope: "profile read", expires_at: nil }
      )
    end
  end
  Rails.logger.info("[dev] Hack Club Auth and Hackatime sign-in are simulated (no HCA credentials on this machine)")
end
