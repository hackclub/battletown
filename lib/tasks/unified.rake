namespace :unified do
  desc "Push approved ships to the YSWS submission base (create only: one new row per approved ship, nothing else is ever written; the base's automation copies it to Unified). Run every 5 minutes from cron; does nothing while the unified_airtable flag is off, the base ids in config/airtable.yml are blank, or AIRTABLE_TOKEN is missing (rows wait)."
  task push: :environment do
    JobRun.record("unified:push") do |run|
      result = UnifiedYsws::Push.run
      run.merge!(result)
      puts "unified:push #{result.map { |name, count| "#{name}=#{count}" }.join(' ')}"
      # A halt (no token, a refused token, a changed table) is a failed run: the staleness monitor then goes red instead of staying green.
      exit 1 if result[:halted].positive?
    end
  end

  desc "One-off: queue the approved ships that were never pushed (approved before the push existed or while its flag was off). A dry run that only prints counts unless APPLY=1; SINCE=YYYY-MM-DD limits it; safe to repeat. Needs the unified_airtable flag on to write."
  task backfill: :environment do
    apply = ENV["APPLY"] == "1"
    abort "unified:backfill: SINCE must look like 2026-12-01" if ENV["SINCE"].present? && !ENV["SINCE"].match?(/\A\d{4}-\d{2}-\d{2}\z/)
    since = Date.iso8601(ENV["SINCE"]).in_time_zone if ENV["SINCE"].present?
    abort "unified:backfill: turn on the unified_airtable flag first (nothing is written, nothing is sent, while it is off)" if apply && !UnifiedYsws::Push.enabled?

    result = UnifiedYsws::Push.backfill(apply: apply, since: since)
    puts "unified:backfill #{result.applied ? 'applied' : 'dry run (APPLY=1 to write)'} to_create=#{result.to_create} created=#{result.created} excluded_staff_and_test=#{result.excluded} without_consented_screenshot=#{result.needs_consent}"
  end

  desc "Put the approved ships that Airtable refused back in the push queue (after fixing why). Only changes Battletown's outbox."
  task retry_failed: :environment do
    puts "unified:retry_failed requeued=#{UnifiedYsws::Push.retry_failed}"
  end
end
