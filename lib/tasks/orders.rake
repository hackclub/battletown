namespace :orders do
  # Shipping addresses are no longer deleted on a schedule (they stay with the order). Kept as a task that deletes nothing so a cron line
  # still pointing at it does not fail; remove the cron line, then this task. Not in config/job_schedule.yml, so it records no run.
  desc "Does nothing: shipping addresses are no longer deleted on a schedule (they stay with the order)"
  task purge_addresses: :environment do
    puts "orders:purge_addresses is off: shipping addresses are kept with their orders, nothing was deleted"
  end

  desc "Delete expired and used address offers (the short-lived lists of addresses from Hack Club Auth). Prints counts only"
  task purge_address_offers: :environment do
    JobRun.record("orders:purge_address_offers") do |run|
      run[:deleted] = AddressOffer.purge_stale
      puts "orders:purge_address_offers deleted=#{run[:deleted]}"
    end
  end
end
