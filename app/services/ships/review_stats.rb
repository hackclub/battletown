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
# ships is nil (the count it came from is carried beside it, so a view can say "from 2 ships"). The "9 in 10" figure is stricter
# (MINIMUM_SAMPLE_NEARLY_ALL ships), and the recent split needs MINIMUM_SPLIT_SAMPLE.
module Ships
  module ReviewStats
    DECIDED = %w[approved rejected changes_needed].freeze
    WINDOW_DAYS = 30
    MINIMUM_SAMPLE = 3
    CACHE_FOR = 5.minutes
    MINIMUM_SAMPLE_NEARLY_ALL = 10 # the 90th percentile of fewer ships is just the slowest one or two
    RECENT_DAYS = 7
    SPLIT_SIZE = 100 # the split looks at this many of the newest decisions, whatever their dates
    MINIMUM_SPLIT_SAMPLE = 10
    # pace = recent_typical_wait / typical_wait: under QUICKER_BELOW is :quicker, up to NORMAL_UP_TO :normal, up to SLOWER_UP_TO :slower,
    # above that :much_slower.
    QUICKER_BELOW = 0.75
    NORMAL_UP_TO = 1.25
    SLOWER_UP_TO = 1.75
    CACHE_KEY = "review-stats/v2".freeze

    # Seconds from sent in to decided, and its median: the shared definitions.
    WAIT_SECONDS_SQL = "EXTRACT(EPOCH FROM (ships.reviewed_at - ships.submitted_at))".freeze
    MEDIAN_SQL = "percentile_cont(0.5) WITHIN GROUP (ORDER BY #{WAIT_SECONDS_SQL})".freeze
    NEARLY_ALL_SQL = "percentile_cont(0.9) WITHIN GROUP (ORDER BY #{WAIT_SECONDS_SQL})".freeze

    # typical_wait: median seconds (nil under MINIMUM_SAMPLE ships); longest_wait: the slowest, same rule. Weeks run Monday to Sunday.
    Week = Data.define(:starts_on, :ends_on, :decided_count, :typical_wait, :longest_wait)
    Day = Data.define(:date, :decided_count, :typical_wait)
    # Seconds are Integers. waiting_buckets keys: :under_a_day, :one_to_three_days, :three_to_seven_days, :over_a_week.
    # nearly_all_wait: 90th percentile over the 30 days (nil under MINIMUM_SAMPLE_NEARLY_ALL ships). recent_typical_wait: median over the last
    # RECENT_DAYS Eastern days (nil under MINIMUM_SAMPLE). pace: :quicker, :normal, :slower or :much_slower, nil when either wait is nil.
    # recent_split: counts of the newest SPLIT_SIZE decisions, { within_a_day:, one_to_three_days:, over_three_days:, sample: } (same edges as
    # waiting_buckets: a day exactly is "one to three", three days exactly is "over three"), nil under MINIMUM_SPLIT_SAMPLE.
    Snapshot = Data.define(:typical_wait, :decided_30d_count, :waiting_count, :decided_7d_count, :oldest_waiting_age, :median_waiting_age,
                           :waiting_buckets, :weeks, :daily, :computed_at, :window_days,
                           :nearly_all_wait, :recent_typical_wait, :pace, :recent_split)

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
      week_window = AdminClock.midnight(today - (RECENT_DAYS - 1))...AdminClock.midnight(today + 1)

      median, nearly_all, count = decided(window).pick(Arel.sql(MEDIAN_SQL), Arel.sql(NEARLY_ALL_SQL), Arel.sql("COUNT(*)"))
      recent_median, recent_count = decided(week_window).pick(Arel.sql(MEDIAN_SQL), Arel.sql("COUNT(*)"))
      typical = shown(median, count)
      recent_typical = shown(recent_median, recent_count)
      waiting = waiting_ages(now)

      Snapshot.new(
        typical_wait: typical, decided_30d_count: count.to_i,
        waiting_count: waiting.size, decided_7d_count: recent_count.to_i,
        oldest_waiting_age: (waiting.max if waiting.size >= MINIMUM_SAMPLE), median_waiting_age: (median_of(waiting) if waiting.size >= MINIMUM_SAMPLE),
        waiting_buckets: buckets(waiting), weeks: weeks(today), daily: daily(today),
        computed_at: now, window_days: WINDOW_DAYS,
        nearly_all_wait: shown(nearly_all, count, minimum: MINIMUM_SAMPLE_NEARLY_ALL), recent_typical_wait: recent_typical,
        pace: pace(recent_typical, typical), recent_split: recent_split
      )
    end

    # How the last week compares with the 30-day typical wait; nil when either is unknown.
    def pace(recent, typical)
      return nil if recent.nil? || typical.nil? || typical.zero?

      ratio = recent.to_f / typical
      if ratio < QUICKER_BELOW then :quicker
      elsif ratio <= NORMAL_UP_TO then :normal
      elsif ratio <= SLOWER_UP_TO then :slower
      else :much_slower
      end
    end

    # The newest SPLIT_SIZE decisions (any date), counted into three groups; nil when fewer than MINIMUM_SPLIT_SAMPLE.
    def recent_split
      waits = decided(nil).order(reviewed_at: :desc, id: :desc).limit(SPLIT_SIZE).pluck(Arel.sql(WAIT_SECONDS_SQL)).map { |seconds| seconds.to_f.floor }
      return nil if waits.size < MINIMUM_SPLIT_SAMPLE

      groups = buckets(waits)
      { within_a_day: groups[:under_a_day], one_to_three_days: groups[:one_to_three_days],
        over_three_days: groups[:three_to_seven_days] + groups[:over_a_week], sample: waits.size }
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
    def shown(value, count, minimum: MINIMUM_SAMPLE)
      value&.to_f&.round if count.to_i >= minimum
    end

    def median_of(numbers)
      sorted = numbers.sort
      middle = sorted.size / 2
      (sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0).round
    end
  end
end
