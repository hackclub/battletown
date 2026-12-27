# Operator tools for moving, checking and cleaning up image storage in R2 (app/services/image_store/*). Each one prints counts and state words only:
# never a key, an id, a bucket, an account, an endpoint or a credential. The destructive ones (backfill, restore, sweep) are a DRY RUN unless APPLY=1.
# The runbook (projects/battletown/runbooks/r2-image-storage.md) says when to run which.
namespace :r2 do
  # The integer arguments the tasks read from the environment (LIMIT=, BATCH=, ...): nil when absent, a clear failure when not a whole number.
  r2_integer = lambda do |name, default = nil|
    value = ENV[name].to_s.strip
    next default if value.empty?

    abort "r2: #{name} must be a whole number" unless value.match?(/\A\d{1,9}\z/)
    value.to_i
  end

  # A missing or unusable R2 configuration, for the tasks that cannot do their job without it.
  r2_require_configured = lambda do |task|
    config = ImageStore::Config.current
    next if config.configured?

    puts "#{task} FAIL not configured problems=#{config.problems.join(',')}"
    exit 1
  end

  desc "Move the pictures that are in Postgres into R2, per table (TABLE=ship_images|boss_images|shop_items|shop_options|slack_profiles|bosses_art|all). DRY RUN (counts only) unless APPLY=1; APPLY=1 needs one table. Options: LIMIT=<rows to move>, BATCH=<rows per read, default 25>, PAUSE_MS=<pause per picture>. Never touches the Postgres copy; safe to repeat and to resume"
  task backfill: :environment do
    JobRun.record("r2:backfill") do |run|
      apply = ENV["APPLY"] == "1"
      table = ENV["TABLE"].to_s.strip.presence || (apply ? nil : "all")
      targets = table && ImageStore::Maintenance.resolve(table)
      abort "r2:backfill needs TABLE=ship_images|boss_images|shop_items|shop_options|slack_profiles|bosses_art#{apply ? '' : '|all'}" if targets.nil? || (apply && table == "all")

      r2_require_configured.call("r2:backfill") if apply
      limit = r2_integer.call("LIMIT")
      batch = r2_integer.call("BATCH", ImageStore::Backfill::DEFAULT_BATCH)
      pause = r2_integer.call("PAUSE_MS", 0)

      ran = ImageStore::Maintenance.with_lock("r2:backfill") do
        results = targets.map do |name, slot|
          result = ImageStore::Backfill.call(name, slot, apply: apply, limit: limit, batch: batch, pause_ms: pause)
          puts ImageStore::Report.line("r2:backfill", apply ? "APPLIED" : "DRY RUN", result,
                                       only: apply ? %i[table moved raced failed corrupt verify_failed remaining duplicates_of_library] : %i[table to_move bytes already_in_r2 corrupt duplicates_of_library])
          result
        end
        run.merge!(ImageStore::Report.counts(results))
        run[:applied] = apply
        if results.any?(&:stopped)
          puts "r2:backfill STOPPED: R2 failed #{ImageStore::Backfill::MAX_CONSECUTIVE_ERRORS} times in a row; run it again later"
          exit 1
        end
      end
      unless ran
        run[:skipped] = 1
        puts "r2:backfill already running"
      end
    end
  end

  desc "Read-only check that every row that points at an R2 object still has a good one: size and hash from the object's HEAD (TABLE=<name>|all, default all). FULL=1 also reads each object back and hashes it. Exits 1 on any problem"
  task verify: :environment do
    JobRun.record("r2:verify") do |run|
      targets = ImageStore::Maintenance.resolve(ENV["TABLE"].to_s.strip.presence || "all") or abort "r2:verify: unknown TABLE"
      r2_require_configured.call("r2:verify")

      ran = ImageStore::Maintenance.with_lock("r2:verify") do
        results = targets.map do |name, slot|
          result = ImageStore::Verify.call(name, slot, full: ENV["FULL"] == "1")
          puts ImageStore::Report.line("r2:verify", ENV["FULL"] == "1" ? "FULL" : nil, result, only: %i[table checked ok missing size_mismatch sha_mismatch no_sha failed])
          result
        end
        run.merge!(ImageStore::Report.counts(results))
        exit 1 if results.any? { |result| result.stopped || result.failed.positive? || (result.missing + result.size_mismatch + result.sha_mismatch).positive? }
      end
      unless ran
        run[:skipped] = 1
        puts "r2:verify already running"
      end
    end
  end

  desc "The way back: copy the pictures that live ONLY in R2 (a key, no Postgres bytes) back into Postgres, verified (TABLE=<name> required). DRY RUN (counts only) unless APPLY=1. Run before rolling the code back to a release without R2"
  task restore: :environment do
    JobRun.record("r2:restore") do |run|
      apply = ENV["APPLY"] == "1"
      targets = ENV["TABLE"].to_s.strip.presence && ImageStore::Maintenance.resolve(ENV["TABLE"])
      abort "r2:restore needs TABLE=ship_images|boss_images|shop_items|shop_options|slack_profiles|bosses_art|all" unless targets
      r2_require_configured.call("r2:restore") if apply

      ran = ImageStore::Maintenance.with_lock("r2:restore") do
        results = targets.map do |name, slot|
          result = ImageStore::Restore.call(name, slot, apply: apply, batch: r2_integer.call("BATCH", 25))
          puts ImageStore::Report.line("r2:restore", apply ? "APPLIED" : "DRY RUN", result, only: apply ? %i[table restored raced corrupt missing failed to_restore] : %i[table to_restore])
          result
        end
        run.merge!(ImageStore::Report.counts(results))
        run[:applied] = apply
        exit 1 if results.any? { |result| result.stopped || (apply && (result.failed + result.corrupt + result.missing).positive?) }
      end
      unless ran
        run[:skipped] = 1
        puts "r2:restore already running"
      end
    end
  end

  desc "Orphan sweeper: list the bucket under images/ and find objects that no row and no pending deletion names and that are older than 24 hours. DRY RUN (counts only) unless APPLY=1. Deletes nothing at all if it would delete more than max(25, 10% of the listing), unless FORCE=1. Options: LIMIT_PAGES=<listing pages>"
  task sweep: :environment do
    JobRun.record("r2:sweep") do |run|
      unless ImageStore.configured?
        # Scheduled weekly: an installation without R2 has nothing to sweep, which is not a failure.
        run[:skipped] = 1
        puts "r2:sweep not configured"
        next
      end

      apply = ENV["APPLY"] == "1"
      ran = ImageStore::Maintenance.with_lock("r2:sweep") do
        begin
          result = ImageStore::Sweep.call(apply: apply, force: ENV["FORCE"] == "1", max_pages: r2_integer.call("LIMIT_PAGES"))
        rescue ImageStore::Error => error
          run[:failed] = 1
          puts "r2:sweep FAIL code=#{error.code}"
          exit 1
        end
        run.merge!(ImageStore::Report.counts(result))
        run[:applied] = apply
        if result.braked
          puts "r2:sweep BRAKE orphans=#{result.orphans} listed=#{result.listed}: nothing was deleted (more than max(25, 10% of the listing)); look first, then FORCE=1 to override"
          exit 1
        end
        puts ImageStore::Report.line("r2:sweep", apply ? "APPLIED" : "DRY RUN", result,
                                     only: apply ? %i[listed young unrecognised referenced pending orphans deleted failed] : %i[listed young unrecognised referenced pending orphans])
      end
      unless ran
        run[:skipped] = 1
        puts "r2:sweep already running"
      end
    end
  end

  desc "Counts only: configuration state, the flag, pictures per table in R2 and in Postgres, pending deletions. The same numbers as /admin/r2"
  task status: :environment do
    snapshot = ImageStore::Stats.snapshot
    puts "r2:status configured=#{snapshot[:configured] ? 'yes' : 'no'} flag=#{snapshot[:flag]} endpoint=#{snapshot[:endpoint_kind]}#{" problems=#{snapshot[:problems].join(',')}" if snapshot[:problems].any?}"
    snapshot[:tables].each do |table|
      puts ImageStore::Report.line("r2:status", nil, table, only: %i[table total in_r2 postgres_only both r2_only percent_moved])
    end
    deletions = snapshot[:deletions]
    puts "r2:status deletions pending=#{deletions[:pending]} stuck=#{deletions[:stuck]} oldest_minutes=#{deletions[:oldest_minutes] || 'none'}"
  end

  desc "Same as r2:drain (delete the objects waiting in the r2_deletions outbox, retrying failures with a growing pause)"
  task drain_deletions: :drain
end
