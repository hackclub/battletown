# How long ships take to get reviewed. The ONE place the wait from "sent in" to "decided" is worked out: /admin (AdminOverview.decision, a
# 14-day window) and the public /queue page (Snapshot, 30 days) both read it, so the median SQL exists once.
#
# A decided ship is approved, rejected or changes_needed. Withdrawn ships have a submitted_at but no reviewed_at and are left out; a
# resubmit is a new row, so it is its own wait. Only people who are measured count (User.analytics_included: staff, simulated players and
# listed testers are out). Days and weeks are Eastern (AdminClock); a ship is placed on the day it was DECIDED.
#
#   Ships::ReviewStats.snapshot   # the public page's figures, cached 5 minutes (CACHE_FOR)
#   Ships::ReviewStats.compute    # the same, worked out now
#
# The snapshot holds aggregates only: no person, project or ship ever reaches the view. Every wait figure built from fewer than MINIMUM_SAMPLE
# ships is nil (the count it came from is carried beside it, so a view can say "from 2 ships").
module Ships
  module ReviewStats
    DECIDED = %w[approved rejected changes_needed].freeze
    WINDOW_DAYS = 30
    MINIMUM_SAMPLE = 3
    CACHE_FOR = 5.minutes
    CACHE_KEY = "review-stats/v1".freeze

    # Seconds from sent in to decided, and its median: the shared definitions.
    WAIT_SECONDS_SQL = "EXTRACT(EPOCH FROM (ships.reviewed_at - ships.submitted_at))".freeze
    MEDIAN_SQL = "percentile_cont(0.5) WITHIN GROUP (ORDER BY #{WAIT_SECONDS_SQL})".freeze

    # typical_wait: median seconds (nil under MINIMUM_SAMPLE ships); longest_wait: the slowest, same rule. Weeks run Monday to Sunday.
    Week = Data.define(:starts_on, :ends_on, :decided_count, :typical_wait, :longest_wait)
    Day = Data.define(:date, :decided_count, :typical_wait)
    # Seconds are Integers. waiting_buckets keys: :under_a_day, :one_to_three_days, :three_to_seven_days, :over_a_week.
    Snapshot = Data.define(:typical_wait, :decided_30d_count, :waiting_count, :decided_7d_count, :oldest_waiting_age, :median_waiting_age,
                           :waiting_buckets, :weeks, :daily, :computed_at, :window_days)

    module_function

    def snapshot
      Rails.cache.fetch("#{CACHE_KEY}/#{AdminClock.zone_name}", expires_in: CACHE_FOR) { compute }
    end

    # Ships decided in a window of instants (reviewed_at), by measured people.
    def decided(window)
      scope = Ship.where(user_id: User.analytics_included.select(:id), status: DECIDED)
      window ? scope.where(reviewed_at: window) : scope
    end

    # [median seconds or nil, approved count, rejected-or-changes_needed count] for /admin. No minimum sample: staff see the raw figure.
    def decision_summary(window)
      decided(window).pick(
        Arel.sql(MEDIAN_SQL),
        Arel.sql("COUNT(*) FILTER (WHERE ships.status = 'approved')"),
        Arel.sql("COUNT(*) FILTER (WHERE ships.status IN ('rejected', 'changes_needed'))")
      )
    end

    def compute(now: Time.current)
      today = AdminClock.today(now)
      window = AdminClock.midnight(today - (WINDOW_DAYS - 1))...AdminClock.midnight(today + 1)
      week_window = AdminClock.midnight(today - 6)...AdminClock.midnight(today + 1)

      median, count = decided(window).pick(Arel.sql(MEDIAN_SQL), Arel.sql("COUNT(*)"))
      waiting = waiting_ages(now)

      Snapshot.new(
        typical_wait: shown(median, count), decided_30d_count: count.to_i,
        waiting_count: waiting.size, decided_7d_count: decided(week_window).count,
        oldest_waiting_age: (waiting.max if waiting.size >= MINIMUM_SAMPLE), median_waiting_age: (median_of(waiting) if waiting.size >= MINIMUM_SAMPLE),
        waiting_buckets: buckets(waiting), weeks: weeks(today), daily: daily(today),
        computed_at: now, window_days: WINDOW_DAYS
      )
    end

    # Ages in seconds of the ships waiting now (measured people only).
    def waiting_ages(now)
      Ship.waiting.where(user_id: User.analytics_included.select(:id)).pluck(:submitted_at).map { |sent| [ (now - sent).to_i, 0 ].max }
    end

    def buckets(ages)
      day = 1.day.to_i
      {
        under_a_day: ages.count { |age| age < day },
        one_to_three_days: ages.count { |age| age >= day && age < 3 * day },
        three_to_seven_days: ages.count { |age| age >= 3 * day && age < 7 * day },
        over_a_week: ages.count { |age| age >= 7 * day }
      }
    end

    # Every Eastern week (Monday to Sunday) from the one holding the first decided ship to this one, newest first; quiet weeks are listed too.
    def weeks(today)
      start_sql = week_start_sql
      rows = decided(nil).group(Arel.sql(start_sql))
                         .pluck(Arel.sql(start_sql), Arel.sql("COUNT(*)"), Arel.sql(MEDIAN_SQL), Arel.sql("MAX(#{WAIT_SECONDS_SQL})"))
                         .to_h { |starts, count, median, longest| [ starts.to_date, [ count.to_i, median, longest ] ] }
      return [] if rows.empty?

      this_week = today.beginning_of_week
      (rows.keys.min..this_week).step(7).map do |starts_on|
        count, median, longest = rows.fetch(starts_on, [ 0, nil, nil ])
        Week.new(starts_on: starts_on, ends_on: starts_on + 6, decided_count: count, typical_wait: shown(median, count), longest_wait: shown(longest, count))
      end.reverse
    end

    # The last WINDOW_DAYS Eastern days, oldest first, one entry each (a quiet day has a count of 0).
    def daily(today)
      first = today - (WINDOW_DAYS - 1)
      date_sql = AdminClock.sql_date("ships.reviewed_at")
      rows = decided(AdminClock.midnight(first)...AdminClock.midnight(today + 1)).group(Arel.sql(date_sql))
                                                                               .pluck(Arel.sql(date_sql), Arel.sql("COUNT(*)"), Arel.sql(MEDIAN_SQL))
                                                                               .to_h { |date, count, median| [ date.to_date, [ count.to_i, median ] ] }
      (first..today).map do |date|
        count, median = rows.fetch(date, [ 0, nil ])
        Day.new(date: date, decided_count: count, typical_wait: shown(median, count))
      end
    end

    # The Monday of the Eastern week a decision falls in, worked out in PostgreSQL (date_trunc('week') starts on Monday).
    def week_start_sql
      zone = ActiveRecord::Base.connection.quote(AdminClock.zone_name)
      "CAST(date_trunc('week', (ships.reviewed_at AT TIME ZONE 'UTC') AT TIME ZONE #{zone}) AS date)"
    end

    # A figure worked out from `count` ships, as whole seconds, or nil when that is too few to publish.
    def shown(value, count)
      value&.to_f&.round if count.to_i >= MINIMUM_SAMPLE
    end

    def median_of(numbers)
      sorted = numbers.sort
      middle = sorted.size / 2
      (sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0).round
    end
  end
end
