namespace :dms do
  desc "Run the DM decider for every player who could need a time-driven message (ship ladder, streak saver, quiet-hours end, bumps). Run every 15 minutes from cron; safe to repeat. Needs a DM message on."
  task decide: :environment do
    JobRun.record("dms:decide") do |run|
      result = Dms::Pacing::Tick.call
      run.merge!(scanned: result.scanned, offered: result.offered, swallowed: result.swallowed)
      puts "dms:decide scanned=#{result.scanned} offered=#{result.offered} swallowed_critical=#{result.swallowed}"
    end
  end

  desc "Old name of dms:decide (the streak saver is part of the decider now)."
  task streak_saver: :decide
end
