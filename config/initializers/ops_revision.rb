# The web process records the code revision it booted on (Ops::Revision, read by the ops watchdog to spot scheduled jobs still running an older build). In
# the background, after the server is up; never delays boot, never raises.
Rails.application.config.after_initialize do
  server = defined?(Rails::Server) || $PROGRAM_NAME.to_s.include?("puma")
  if server && !Rails.env.test? && Ops::Revision.current
    Thread.new do
      sleep 10
      Ops::Revision.record_boot
    rescue StandardError => error
      Rails.logger.warn("Ops revision boot record failed: #{error.class.name}")
    end
  end
end
