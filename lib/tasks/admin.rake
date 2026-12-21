# Keeps the /admin numbers warm (AdminCache): works out each cached section for the Eastern today when its entry is missing or older than
# AdminCache::TTL, so that a request never has to. Run every 5 minutes from cron (config/job_schedule.yml). Prints counts only.
namespace :admin do
  desc "Work out the cached /admin numbers (hours, people, pipeline, program) that are missing or stale. Run every 5 minutes from cron"
  task warm: :environment do
    JobRun.record("admin:warm") do |counts|
      today = AdminClock.today.iso8601
      names = { overview_hours: {}, overview_people: {}, overview_pipeline: {}, overview_program: {} }
      names.each do |name, params|
        AdminCache.compute(name, { today: today }.merge(params))
        counts[name] = 1
      end
      puts "admin:warm day=#{today} sections=#{names.size}"
    end
  end
end
