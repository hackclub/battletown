module Ships
  module Warnings
    # "Commit as you work, about once an hour." Compares the window's commits (the repository's, every author, in the player's own days) with the coded
    # time per day. Warns for the first rule that fits (the facts name it as `reason`):
    #   no_commits         none at all for MIN_HOURS or more of coding
    #   one_commit         a single commit for the whole window (one big upload)
    #   burst              the commits all fall within BURST_SPAN of the coded hours (their first-to-last time is a quarter of the hours or less), or at least
    #                      BURST_END_SHARE of them in the last hour (five or more commits): committed at the end, not while working
    #   too_few            under MIN_PER_HOUR commits per coded hour, from 3 hours of coding
    #   uncommitted_days   UNCOMMITTED_SHARE of the coded time, and at least UNCOMMITTED_MIN_HOURS, fell on days nothing was committed (a first commit long
    #                      after the work began, or a long gap)
    # Thresholds were set on the backtest (`rake ships:backtest_warnings`, 82 decided ships): the lowest rate any approved ship had was about one commit per
    # hour, and every approved ship's commits were spread over more than half its coded hours.
    # On a host we cannot read the check is :unchecked.
    class CommitCadence
      MIN_HOURS = 1.5
      MIN_PER_HOUR = 0.75
      MIN_HOURS_FOR_RATE = 3.0
      BURST_SPAN = 0.25
      BURST_END_SHARE = 0.75
      UNCOMMITTED_SHARE = 0.6
      UNCOMMITTED_MIN_HOURS = 4.0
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
        elsif commits.size == 1 then "one_commit"
        elsif hours >= 2 && (span_hours < BURST_SPAN * hours || (commits.size >= 5 && last_hour.to_f / commits.size >= BURST_END_SHARE)) then "burst"
        elsif hours >= MIN_HOURS_FOR_RATE && per_hour < MIN_PER_HOUR then "too_few"
        elsif bare_hours >= UNCOMMITTED_MIN_HOURS && bare_hours / hours >= UNCOMMITTED_SHARE then "uncommitted_days"
        end
        reason ? Warnings.warn("commit_cadence", facts.merge(reason: reason)) : Warnings.ok("commit_cadence", facts)
      end
    end
  end
end
