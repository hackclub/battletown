# Copies one program's ships from Airtable into the local table (YswsImport::Sync), in the background. Never raises: a failed run is recorded in
# JobRun ("<program>:sync") for the admin page, and the old rows keep serving. Production runs Active Job in-process (:async); a job lost to a
# restart is asked for again by the next sign-in (Sync.kick_if_stale) or the hourly cron. Without a program it syncs every program, one after the other.
class YswsSyncJob < ApplicationJob
  queue_as :default

  def perform(program_key = nil)
    programs = program_key ? [ YswsImport::Program.lookup(program_key) ].compact : YswsImport::Program.every
    programs.each { |program| sync(program) }
  end

  private

  def sync(program)
    YswsImport::Sync.run(program: program)
  rescue StandardError => error
    reason = error.try(:safe_reason)
    Rails.logger.warn("YswsSyncJob failed for #{program.key} (#{error.class.name}#{": #{reason}" if reason})")
  end
end
