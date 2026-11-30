# Development only, and only when this machine has no Hack Club Auth credentials: sign-in and the Hackatime link are simulated with
# OmniAuth's test mode, so the whole first-run flow can be walked as a brand-new person (Armand, 2026-11-30: "you can simulate it").
# Every press of a sign-in button makes a NEW person (a fresh Hack Club id and Hackatime id), and the real callbacks
# (SessionsController#create, HackatimeConnectionsController#create) run on the simulated answer, so nothing else is faked.
Rails.application.config.after_initialize do
  next unless Rails.env.development?

  hca_id = ENV["HCA_CLIENT_ID"].presence || Rails.application.credentials.dig(:hca, :client_id)
  next if hca_id.present? || ENV["DEV_REAL_AUTH"].present?

  OmniAuth.config.test_mode = true
  Rails.configuration.x.hackatime.sign_in_chain = true # Hack Club, then straight on to Hackatime, as in production
  OmniAuth.config.before_request_phase = lambda do |env|
    provider = env["PATH_INFO"].to_s.split("/")[2]
    case provider
    when "hack_club"
      n = SecureRandom.random_number(10_000)
      OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(
        provider: "hack_club", uid: "sim-#{SecureRandom.hex(6)}",
        extra: { raw_info: { "name" => "New Tester #{n}", "email" => "new-tester-#{n}@example.com",
                             "verification_status" => "needs_submission", "ysws_eligible" => false } } # new teens are usually not ID-verified yet (Armand, 2026-11-30)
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

# With simulated sign-in the Hackatime token is fake, so Hackatime's project list is simulated too: a Battletown project shows up
# there (as its name in lowercase-with-dashes, or "my-first-game" when it has no name) about 15 seconds after it is made, the way a real one appears once you have coded in it.
# That lets the link page's "write a line, it'll show up here" wait be walked for real.
if Rails.env.development?
  Rails.application.config.to_prepare do
    next if ENV["HCA_CLIENT_ID"].present? || Rails.application.credentials.dig(:hca, :client_id).present? || ENV["DEV_REAL_AUTH"].present?

    Hackatime::ProjectNames.singleton_class.prepend(Module.new do
      def for(user, **options)
        token = user.hackatime_connection&.access_token.to_s
        return super unless token.start_with?("sim-")

        linked = user.projects.flat_map(&:hackatime_project_names)
        names = user.projects.where(created_at: ..15.seconds.ago).map { |project| project.name.parameterize.presence || "my-first-game" }.compact_blank - linked
        # Someone who has made no project at all has still "coded": their first Hackatime project shows up 15 seconds after they connected.
        # (DEV_SIM_TWO_HACKATIME_PROJECTS=1 gives them a second one, so the dashboard's pick list shows instead of the automatic link.)
        if user.projects.none? && user.hackatime_connection.created_at <= 15.seconds.ago
          names << "my-first-game"
          names << "pocket-pets" if ENV["DEV_SIM_TWO_HACKATIME_PROJECTS"].present?
        end
        names -= linked
        Hackatime::ProjectNames::Result.new(ok: true, names: names.uniq.sort)
      end
    end)
  end
end
