module Ships
  module Warnings
    # "Commit as you work, about once an hour." Compares the window's commits (the repository's, in the player's own days) with the coded time per day:
    #   - no commits at all for the coded hours,
    #   - fewer than MIN_PER_HOUR commits per coded hour (one big upload),
    #   - a long stretch of coded days with no commit on them: UNCOMMITTED_SHARE of the coded time (and at least UNCOMMITTED_MIN_HOURS) fell on days nothing was
    #     committed, which covers a first commit long after the work began and long gaps between commits.
    # Ships under MIN_HOURS of coding are not judged. Commits come from the repository (every author) or, on a host we cannot read, the check is :unchecked.
    class CommitCadence
      MIN_HOURS = 2.0
      MIN_PER_HOUR = 0.5
      UNCOMMITTED_SHARE = 0.5
      UNCOMMITTED_MIN_HOURS = 2.0
      # A day with less coding than this does not need its own commit.
      MIN_DAY_SECONDS = 1800

      def self.call(context) = new(context).result

      def initialize(context)
        @context = context
      end

      def result
        commits = @context.source.commits
        return Warnings.unchecked("commit_cadence", "commits could not be read") if commits.nil?

        hours = @context.hours
        return Warnings.ok("commit_cadence", hours: hours.round(2), commits: commits.size, skipped: "under #{MIN_HOURS} hours") if hours < MIN_HOURS

        commit_days = commits.map { |commit| @context.local_date(commit[:at]) }.uniq
        bare = @context.days.select { |date, seconds| seconds >= MIN_DAY_SECONDS && commit_days.exclude?(date) }
        bare_hours = bare.sum { |_, seconds| seconds } / 3600.0
        first_day = commit_days.min
        before_first = first_day ? @context.days.select { |date, _| date < first_day }.sum { |_, seconds| seconds } / 3600.0 : hours
        per_hour = commits.size / hours
        times = commits.map { |commit| commit[:at].to_f }
        span_hours = times.any? ? (times.max - times.min) / 3600.0 : 0.0
        gaps = times.each_cons(2).map { |a, b| (b - a) / 3600.0 }
        last_hour = times.any? ? times.count { |at| times.max - at <= 3600 } : 0
        facts = { hours: hours.round(2), commits: commits.size, per_hour: per_hour.round(2), commit_days: commit_days.size, coded_days: @context.days.size,
                  hours_on_days_without_commits: bare_hours.round(2), hours_before_first_commit: before_first.round(2),
                  span_hours: span_hours.round(2), max_gap_hours: (gaps.max || 0).round(2), in_last_hour: last_hour }

        reason = if commits.empty? then "no_commits"
        elsif per_hour < MIN_PER_HOUR then "too_few"
        elsif bare_hours >= UNCOMMITTED_MIN_HOURS && bare_hours / hours >= UNCOMMITTED_SHARE then "uncommitted_days"
        end
        reason ? Warnings.warn("commit_cadence", facts.merge(reason: reason)) : Warnings.ok("commit_cadence", facts)
      end
    end
  end
end
