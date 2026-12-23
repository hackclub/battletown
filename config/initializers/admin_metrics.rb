# Read config/game.yml `admin:` once at boot (AdminMetrics::Config, which raises on a bad value), so a wrong minimum or time zone stops the app
# from starting instead of failing on the first admin page or hourly snapshot. Reading a YAML file needs no database.
Rails.application.config.after_initialize do
  AdminMetrics::Config.current
end
