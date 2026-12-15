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

namespace :terra do
  desc "Pay Terra's milestone bonus to everyone on Terra's list who has reached it and not been paid (needs the terra_bonus flag). Safe to repeat; run every 15 minutes or so from cron."
  task pay_milestones: :environment do
    JobRun.record("terra:pay_milestones") do |run|
      result = YswsImport::Milestone::PayPending.scan
      run.merge!(enabled: Features.enabled?(:terra_bonus), scanned: result.scanned, paid: result.paid)
      puts "terra:pay_milestones enabled=#{Features.enabled?(:terra_bonus)} scanned=#{result.scanned} paid=#{result.paid}"
    end
  end
end
