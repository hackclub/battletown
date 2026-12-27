# Drains the Airtable outbox (Nps::AirtablePush). Queued a few seconds after an answer is saved while the flag `nps_airtable` is on; the
# rake task `nps:push_airtable` (cron, every 5 minutes) does the same work and is what the monitor watches, so a job lost to a restart of the
# in-process :async adapter costs nothing. A no-op with the flag off or no token. Runs never overlap (an advisory lock), and it never raises.
module Nps
  class AirtablePushJob < ApplicationJob
    queue_as :default

    def perform
      Nps::AirtablePush.run
    rescue StandardError => error
      Rails.logger.warn("Nps::AirtablePushJob failed (#{error.class})")
    end
  end
end
