# Operator tools for image storage in Cloudflare R2 (app/services/image_store/**). They print counts and state words only: never a key, a bucket, an
# account, an endpoint or a credential.
namespace :r2 do
  desc "Round trip of one tiny object under _check/ (put, head, get, list, delete) against the configured R2 bucket; prints OK or FAIL step=... code=... and exits 1 on FAIL. Run it once after setting the R2_* variables"
  task check: :environment do
    JobRun.record("r2:check") do |run|
      config = ImageStore::Config.current
      unless config.configured?
        puts "r2:check FAIL step=config problems=#{config.problems.join(',')}"
        run[:configured] = 0
        exit 1
      end

      begin
        steps = ImageStore.check!
        steps.each_key { |step| run[step] = 1 }
        puts "r2:check OK #{steps.map { |step, state| "#{step}=#{state}" }.join(' ')} region=auto path_style=yes checksums=when_required"
      rescue ImageStore::Error => error
        puts "r2:check FAIL step=#{error.step || 'unknown'} code=#{error.code}"
        run[:failed] = 1
        exit 1
      end
    end
  end

  desc "Delete the objects waiting in the r2_deletions outbox (retries the ones that failed, with a growing pause) and prune finished rows older than 14 days. Safe to repeat; run every 5 minutes"
  task drain: :environment do
    JobRun.record("r2:drain") do |run|
      unless ImageStore.configured?
        # Nothing can be deleted without R2, but nothing is lost either: the rows stay pending and the admin page shows how many.
        run[:skipped] = ImageStore::Deletions.pending_stats[:pending]
        puts "r2:drain not configured pending=#{run[:skipped]}"
        next
      end

      totals = Hash.new(0)
      10.times do # a few rounds of 200; a failed one is not due again until its pause is over, so this ends
        result = ImageStore::Deletions.drain(limit: 200)
        result.to_h.each { |name, count| totals[name] += count }
        break if result.done + result.failed + result.cancelled < 200
      end
      pruned = ImageStore::Deletions.prune
      stats = ImageStore::Deletions.pending_stats
      run.merge!(done: totals[:done], failed: totals[:failed], cancelled: totals[:cancelled], pruned: pruned, pending: stats[:pending], stuck: stats[:stuck])
      puts "r2:drain done=#{totals[:done]} failed=#{totals[:failed]} cancelled=#{totals[:cancelled]} pruned=#{pruned} pending=#{stats[:pending]} stuck=#{stats[:stuck]}"
    end
  end
end
