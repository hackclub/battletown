# Copies the Crescent ships from Airtable into the local table (YswsImport::Sync), in the background. Never raises: a failed run is recorded in JobRun
# ("crescent:sync") for the admin page, and the old rows keep serving. Production runs Active Job in-process (:async); a job lost to a restart is
# asked for again by the next sign-in (Sync.kick_if_stale) or the hourly cron.
class CrescentSyncJob < ApplicationJob
  queue_as :default

  def perform
    YswsImport::Sync.run
  rescue StandardError => error
    reason = error.try(:safe_reason)
    Rails.logger.warn("CrescentSyncJob failed (#{error.class.name}#{": #{reason}" if reason})")
  end
end
