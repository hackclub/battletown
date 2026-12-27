module Hours
  # Records, once per user and local date, when the day's coding reached the streak's quick mark COUNTING ONLY coding after the cooldown ended
  # (DayMark, Game::StreakCalculator). The cooldown end is the previous counted day's mark plus streaks.cooldown_hours, which is stored, so it is
  # known at sync time. Called by Hours::Sync for the dates it just reported.
  #
  # For a date whose counted total is at the mark, inside the ledger's backfill window, and without a final mark yet:
  #   1. ask the source (Hackatime::Source#mark_instant: the user's linked-project heartbeat spans, ONE call, only for a day that is at the mark
  #      and not yet marked), summing only span time at or after the cooldown end. A Time is the mark; :short means the spans are known and
  #      the post-cooldown coding is not at the mark, so the day is stored blocked (reached_at NULL) and looked at again on a later sync.
  #   2. when the source cannot say (nil), use the ledger's own credit times: HourEntry#recorded_at is the sync that credited each slice of time,
  #      so the day's post-cooldown time is what was credited at or after the cooldown end, and the mark is the first credit at which that
  #      reaches the mark. Only for today and yesterday, so a backfill or an import (one time on every row) never stamps old days. Older days
  #      stay unmarked: an unknown instant never blocks a streak day. This slightly over-counts the post-cooldown time (time coded before the end
  #      but first synced after it counts), so it can open a day a little early.
  # With no previous counted mark there is no cooldown to wait out and the mark is simply when the total reached 15 minutes.
  # A final mark is never rewritten. A Hackatime failure leaves the date as it was for the next sync to try again.
  module Marks
    module_function

    def record(user, dates, source:, now: Time.current, config: Game::Config.current)
      today = Days.today(user.time_zone, now: now)
      oldest = today - Config.current.max_backfill_days
      candidates = Array(dates).uniq.select { |date| date >= oldest && date <= today + 1 }.sort
      return 0 if candidates.empty?

      existing = DayMark.where(user_id: user.id, local_date: candidates).index_by(&:local_date)
      written = 0
      candidates.each do |date|
        next if existing[date]&.reached_at
        next if Totals.seconds_for_date(user, date) < config.quick_seconds

        not_before = cooldown_end(user, date, config)
        found = from_source(source, user, date, not_before, config)
        found = from_ledger(user, date, not_before, now, today, config) if found.nil?
        next if found.nil?

        reached, kind = normalize(found)
        row = existing[date] || DayMark.new(user: user, local_date: date)
        next if row.persisted? && reached.nil?

        row.update!(reached_at: reached, source: kind)
        written += 1
      rescue Hackatime::Client::Error, ActiveRecord::RecordNotUnique
        next
      end
      written
    end

    # [Time or nil, source name] from a Time (spans), :short (spans known, not enough after the cooldown) or [Time, "sync"] / :short (ledger).
    def normalize(found)
      return [ found, "heartbeats" ] if found.is_a?(Time)
      return [ nil, "heartbeats" ] if found == :short

      found
    end

    # The previous counted day's mark plus the cooldown: the latest earlier day with a final mark. nil when there is none (or no cooldown).
    def cooldown_end(user, date, config)
      return nil if config.cooldown_seconds.zero?

      last = DayMark.where(user_id: user.id).where(local_date: ...date).where.not(reached_at: nil).order(:local_date).last
      last && last.reached_at + config.cooldown_seconds
    end

    # Time, :short, or nil (the source cannot say).
    def from_source(source, user, date, not_before, config)
      return nil unless source.respond_to?(:mark_instant)

      source.mark_instant(user: user, date: date, needed: config.quick_seconds, not_before: not_before)
    end

    # [Time, "sync"], :short (credited, but not enough after the cooldown end yet) or nil (too old to trust the credit times).
    def from_ledger(user, date, not_before, now, today, config)
      return nil if date < today - 1

      running = 0
      Totals.counted_for(user, date).order(:recorded_at, :id).pluck(:seconds, :recorded_at).each do |seconds, recorded_at|
        next if not_before && recorded_at < not_before

        running += seconds
        return [ not_before ? [ recorded_at, not_before ].max : recorded_at, "sync" ] if running >= config.quick_seconds
      end
      :short
    end
  end
end
