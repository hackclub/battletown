namespace :dms do
  desc "Offer the evening streak saver DM to players with a streak of 2+ days whose day has not counted (their local 18:00 to 21:00; needs the dm message on). Run every 15 minutes from cron; safe to repeat."
  task streak_saver: :environment do
    JobRun.record("dms:streak_saver") do |run|
      result = Dms::StreakSaver.scan
      run.merge!(scanned: result.scanned, offered: result.offered)
      puts "dms:streak_saver scanned=#{result.scanned} offered=#{result.offered}"
    end
  end
end
