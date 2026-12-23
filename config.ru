# This file is used by Rack-based servers to start the application.

require_relative "config/environment"

# Before Puma listens, so the first visitors after a deploy do not pay for the process's start-up (app/services/server_warmup.rb).
ServerWarmup.call if Rails.env.production? && ENV["SKIP_SERVER_WARMUP"].blank?

run Rails.application
Rails.application.load_server
