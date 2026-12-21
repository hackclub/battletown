# The ops watchdog (Ops::Watchdog): notices a scheduled job on an old build, stuck, failing or near its time limit, and DMs over the daily limit, and DMs staff
# (ADMIN_SLACK_IDS) once a day per problem. Run every 15 minutes from cron (config/job_schedule.yml). Prints counts only, no names.
namespace :ops do
  desc "Check the scheduled jobs and the DM limits and alert staff on Slack. Run every 15 minutes from cron"
  task watchdog: :environment do
    JobRun.record("ops:watchdog") do |counts|
      result = Ops::Watchdog.call
      counts[:problems] = result.problems.size
      counts[:alerted] = result.alerted
      puts "ops:watchdog problems=#{result.problems.size} alerted=#{result.alerted}" + (result.problems.empty? ? "" : " keys=#{result.problems.map(&:key).join(',')}")
    end
  end
end
