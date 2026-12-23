namespace :hca do
  # Stored Hack Club Auth credentials are no longer deleted when they expire: an expired row stays but is never used (HcaCredential#usable?).
  # Kept as a task that deletes nothing so a cron line still pointing at it does not fail; remove the cron line, then this task. Not in
  # config/job_schedule.yml, so it records no run.
  desc "Does nothing: expired Hack Club Auth credentials are no longer deleted (they are never used past their time)"
  task purge_credentials: :environment do
    puts "hca:purge_credentials is off: expired credentials are kept but never used, nothing was deleted"
  end
end
