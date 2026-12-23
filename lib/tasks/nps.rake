namespace :nps do
  desc "Empty NPS free-text answers older than nps.comment_retention_days (config/game.yml); scores are kept. Run daily from cron."
  task prune: :environment do
    JobRun.record("nps:prune") do |run|
      run[:emptied] = Nps::Prune.call
      puts "nps:prune emptied=#{run[:emptied]}"
    end
  end

  desc "One-off: give everyone who already answered the survey a cadence row (nps_states). A dry run unless APPLY=1; safe to repeat."
  task backfill_states: :environment do
    result = Nps::BackfillStates.call(apply: ENV["APPLY"] == "1")
    puts "nps:backfill_states #{result.applied ? 'applied' : 'dry run (APPLY=1 to write)'} to_create=#{result.to_create} to_update=#{result.to_update} unchanged=#{result.unchanged}"
  end

  desc "Staged timing: open the \"closing\" ask for everyone with a \"played\" ask during the last days of the program, and expire the ones still open after it. Run daily from cron; safe to repeat."
  task open_closing: :environment do
    JobRun.record("nps:open_closing") do |run|
      result = Nps::Asks.run_closing
      run.merge!(result)
      puts "nps:open_closing #{result.map { |name, count| "#{name}=#{count}" }.join(' ')}"
    end
  end

  desc "One-off for staged timing: open the played and stuck asks that players already past a threshold would have had; a player who already answered the survey has their last answer count as the played ask. A dry run that only prints counts unless APPLY=1; safe to repeat. Run it once, before turning nps_stages on."
  task backfill_asks: :environment do
    result = Nps::BackfillAsks.call(apply: ENV["APPLY"] == "1")
    puts "nps:backfill_asks #{result.applied ? 'applied' : 'dry run (APPLY=1 to write)'} participants=#{result.participants} played_opened=#{result.played_opened} " \
         "played_closed_as_answered=#{result.played_closed_as_answered} stuck_opened=#{result.stuck_opened} unchanged=#{result.unchanged}"
  end

  desc "Push waiting NPS entries to Airtable (one row per person per day in the NPS table, created, then updated when the person adds to it that day; nothing else is ever written). Run every 5 minutes from cron; does nothing while the nps_airtable flag is off, and with no AIRTABLE_TOKEN it leaves the rows pending."
  task push_airtable: :environment do
    JobRun.record("nps:push_airtable") do |run|
      result = Nps::AirtablePush.run
      run.merge!(result)
      puts "nps:push_airtable #{result.map { |name, count| "#{name}=#{count}" }.join(' ')}"
      # A halt (no token, a refused token, a changed table) is a failed run: the staleness monitor then goes red instead of staying green.
      exit 1 if result[:halted].positive?
    end
  end

  desc "One-off: queue the answers that were never pushed to Airtable (given before the push existed or while its flag was off). A dry run that only prints counts unless APPLY=1; SINCE=YYYY-MM-DD limits it; safe to repeat. Needs the nps and nps_airtable flags on to write."
  task backfill_airtable: :environment do
    apply = ENV["APPLY"] == "1"
    abort "nps:backfill_airtable: SINCE must look like 2026-12-01" if ENV["SINCE"].present? && !ENV["SINCE"].match?(/\A\d{4}-\d{2}-\d{2}\z/)
    since = Date.iso8601(ENV["SINCE"]).in_time_zone if ENV["SINCE"].present?
    abort "nps:backfill_airtable: turn on the nps and nps_airtable flags first (nothing is written, nothing is sent, while they are off)" if apply && !Nps::AirtablePush.enabled?

    result = Nps::AirtablePush.backfill(apply: apply, since: since)
    puts "nps:backfill_airtable #{result.applied ? 'applied' : 'dry run (APPLY=1 to write)'} to_create=#{result.to_create} created=#{result.created} excluded_staff_and_test=#{result.excluded}"
  end

  desc "Put the NPS answers that Airtable refused back in the push queue (after fixing why). Only changes Battletown's outbox."
  task retry_failed_airtable: :environment do
    puts "nps:retry_failed_airtable requeued=#{Nps::AirtablePush.retry_failed}"
  end
end
