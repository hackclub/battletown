namespace :coins do
  desc "Release every coin hold whose boss has ended (needs no flag; safe to repeat and to run twice at once). Run every 15 minutes or so from cron."
  task release_holds: :environment do
    JobRun.record("coins:release_holds") do |run|
      released = Coins::Hold.reconcile
      run.merge!(released: released)
      puts "coins:release_holds released=#{released}"
    end
  end
end
