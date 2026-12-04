# Drains the Unified YSWS outbox (UnifiedYsws::Push). Queued a few seconds after a ship is approved while the flag `unified_airtable` is on; the
# rake task `unified:push` (cron, every 5 minutes) does the same work and is what the monitor watches, so a job lost to a restart of the in-process
# :async adapter costs nothing. A no-op with the flag off or no token. Runs never overlap (an advisory lock), and it never raises.
module UnifiedYsws
  class PushJob < ApplicationJob
    queue_as :default

    def perform
      UnifiedYsws::Push.run
    rescue StandardError => error
      Rails.logger.warn("UnifiedYsws::PushJob failed (#{error.class})")
    end
  end
end
