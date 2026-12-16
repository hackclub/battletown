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
    puts "unified:backfill #{result.applied ? 'applied' : 'dry run (APPLY=1 to write)'} to_create=#{result.to_create} created=#{result.created} excluded_staff_and_test=#{result.excluded}"
  end

  desc "Put the approved ships that Airtable refused back in the push queue (after fixing why). Only changes Battletown's outbox."
  task retry_failed: :environment do
    puts "unified:retry_failed requeued=#{UnifiedYsws::Push.retry_failed}"
  end

  desc "Read only: for every submitted or approved ship, ask the Unified YSWS DB whether another program already holds a record that could include its time (a possible double claim: the same code URL, the same playable link, or the same person naming one of its Hackatime projects). One line per ship and a totals line. Prints no email, name or address, reads fresh (not the cache) and writes nothing to the database or to Airtable; it waits the lookup interval between ships."
  task audit_double_claims: :environment do
    config = Airtable::UnifiedLookupConfig.current
    totals = Hash.new(0)
    Ship.where(status: %w[submitted approved]).find_each do |ship|
      verdict = UnifiedYsws::DoubleClaim.check(ship, force: true)
      window = UnifiedYsws::Row.date_range(ship)
      result = if verdict.unchecked?
        totals[:not_checked] += 1
        "not checked (#{verdict.reason})"
      elsif verdict.possible.empty?
        totals[:clear] += 1
        "clear"
      else
        totals[:possible] += 1
        verdict.possible.map do |claim|
          "possible double claim #{claim.record_id} #{claim.program}, #{claim.approved_at ? "approved #{claim.approved_at}" : 'no approval date'}, " \
            "#{claim.hours ? UnifiedYsws::Row.hours_text(claim.hours) : 'hours unknown'}, #{claim.ties.join(' and ')}"
        end.join("; ")
      end
      result += " (#{verdict.more_note})" if verdict.more_note
      puts "ship #{ship.id} #{ship.status} #{window}: #{result}"
      sleep(config.min_interval) if config.min_interval.positive?
    end
    puts "unified:audit_double_claims ships=#{totals.values.sum} clear=#{totals[:clear]} possible_double_claims=#{totals[:possible]} not_checked=#{totals[:not_checked]}"
  end

  desc "Finds ships another program already counted (the same code URL or playable link) and moves their hours (Ships::DoubleClaimFloor). DRY RUN unless APPLY=1: a dry run reads Unified fresh (it leaves no verdict in the cache for APPLY to reuse) and only prints, per waiting or changes-needed ship, the record ids, program, cutoff date and the hours before and after; no names or emails; it writes nothing. APPLY=1 stores the cutoffs, rewrites waiting ships and returns the ones with nothing left, and needs the Flipper flag double_claim_floor on."
  task apply_double_claim_cutoffs: :environment do
    apply = ENV["APPLY"] == "1"
    config = Airtable::UnifiedLookupConfig.current
    puts "unified:apply_double_claim_cutoffs #{apply ? 'APPLYING' : 'dry run (APPLY=1 to apply)'}; flag double_claim_floor is #{HackatimeNameFloor.enabled? ? 'on' : 'OFF'}"
    totals = Hash.new(0)
    listed = Set.new # a person's other waiting ships come up with each of their ships: each is listed once
    Ship.where(status: %w[submitted changes_needed]).order(:id).find_each do |ship|
      if apply
        outcome = Ships::DoubleClaimFloor.call(ship)
        totals[outcome.status] += 1
        label = outcome.status == :empty_pending ? "held for review (nothing left, a reviewer sends it back)" : outcome.status
        puts "ship #{ship.id} #{label}#{" #{Ships::Limits.format(outcome.before)} h -> #{Ships::Limits.format(outcome.after)} h" if outcome.before}" unless %i[none skipped].include?(outcome.status)
      else
        plan = Ships::DoubleClaimFloor.plan(ship)
        totals[plan ? :would_change : :none] += 1
        next unless plan

        records = plan[:claims].map { |id, program, date, hours| "#{id} #{program} #{date.iso8601}#{" #{hours} h" if hours}" }.join("; ")
        plan[:ships].each do |entry|
          next unless listed.add?(entry[:ship].id)

          says = { held: "nothing left: held for review, a reviewer sends it back", returned: "nothing left: returned for changes", recomputed: "hours moved",
                   unreproducible: "its hours cannot be recalculated exactly: left as it is", floors_only: "only the cutoff is stored" }.fetch(entry[:status])
          puts "ship #{entry[:ship].id} #{entry[:ship].status}: #{records}; #{Ships::Limits.format(entry[:before])} h -> #{Ships::Limits.format(entry[:after])} h (#{says})"
        end
      end
      sleep(config.min_interval) if config.min_interval.positive?
    end
    puts "unified:apply_double_claim_cutoffs #{totals.map { |key, count| "#{key}=#{count}" }.join(' ')}"
  end
end
