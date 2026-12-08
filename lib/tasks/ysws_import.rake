# One task per YSWS program: copies the program's ships from Airtable into the local table (what sign-in matches against). Run hourly from cron
# (config/job_schedule.yml); safe to repeat. Also what the admin's Sync now runs, through YswsSyncJob. Each program's body is spelled out so the cron
# table check (test/services/job_schedule_test.rb) can see that it records its runs.
module YswsImportRake
  def self.sync(program_key, run)
    program = YswsImport::Program.find(program_key)
    result = YswsImport::Sync.perform(run, program: program)
    puts result == :skipped ? "#{program.sync_job} skipped" : "#{program.sync_job} fetched=#{result.fetched} created=#{result.created} screenshots=#{result.screenshots}"
  end
end

namespace :crescent do
  desc "Copy the Crescent ships from Airtable into the local table (what sign-in matches against). Run hourly from cron; safe to repeat."
  task sync: :environment do
    next puts("crescent:sync skipped (breaker open)") if YswsImport::Sync.skip?

    JobRun.record("crescent:sync") { |run| YswsImportRake.sync("crescent", run) }
  end
end

namespace :terra do
  desc "Copy the Terra ships from Airtable into the local table (what sign-in matches against). Run hourly from cron; safe to repeat."
  task sync: :environment do
    next puts("terra:sync skipped (breaker open)") if YswsImport::Sync.skip?

    JobRun.record("terra:sync") { |run| YswsImportRake.sync("terra", run) }
  end
end
