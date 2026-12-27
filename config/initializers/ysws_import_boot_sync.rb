# One sync per program soon after the web server boots, in the background, when the local copy is empty or old (YswsImport::Sync.kick_if_stale; a
# no-op unless the real Airtable source is in use). Never delays boot, never raises.
Rails.application.config.after_initialize do
  server = defined?(Rails::Server) || $PROGRAM_NAME.to_s.include?("puma")
  if server && !Rails.env.test? && YswsImport.real?
    Thread.new do
      sleep 15
      YswsImport::Sync.kick_if_stale
    rescue StandardError => error
      Rails.logger.warn("YswsImport boot sync failed: #{error.class.name}")
    end
  end
end
