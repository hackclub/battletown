namespace :crescent do
  desc "Copy the Crescent ships from Airtable into the local table (what sign-in matches against). Run hourly from cron; safe to repeat. Also the admin's Sync now."
  task sync: :environment do
    if YswsImport::Sync.skip?
      puts "crescent:sync skipped (breaker open)"
      next
    end

    JobRun.record("crescent:sync") do |run|
      result = YswsImport::Sync.perform(run)
      puts result == :skipped ? "crescent:sync skipped" : "crescent:sync fetched=#{result.fetched} created=#{result.created} screenshots=#{result.screenshots}"
    end
  end
end
