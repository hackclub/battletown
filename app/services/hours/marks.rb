module Hours
  # Records, once per user and local date, the instant the day's coding reached the streak's quick mark (DayMark), for the streak cooldown
  # (Game::StreakCalculator). Called by Hours::Sync for the dates it just reported.
  #
  # For a date whose counted total is at the mark and that has no DayMark yet, and that is inside the ledger's backfill window:
  #   1. ask the source (Hackatime::Source#mark_instant: the user's linked-project heartbeat spans, ONE call, only now that the day just crossed);
  #   2. if it cannot say, use the time of this sync, the first moment we saw the total at the mark (`sync`), but only for today or yesterday so a
  #      backfill never stamps many old days with one time. Older days stay unmarked: an unknown instant never blocks a streak day.
  # A row is never rewritten. A Hackatime failure leaves the date unmarked for the next sync to try again.
  module Marks
    module_function

    def record(user, dates, source:, now: Time.current, config: Game::Config.current)
      today = Days.today(user.time_zone, now: now)
      oldest = today - Config.current.max_backfill_days
      candidates = Array(dates).uniq.select { |date| date >= oldest && date <= today + 1 }
      return 0 if candidates.empty?

      have = DayMark.where(user_id: user.id, local_date: candidates).pluck(:local_date)
      written = 0
      (candidates - have).sort.each do |date|
        next if Totals.seconds_for_date(user, date) < config.quick_seconds

        reached = source.respond_to?(:mark_instant) ? source.mark_instant(user: user, date: date, needed: config.quick_seconds) : nil
        kind = "heartbeats" if reached
        unless reached
          next if date < today - 1

          reached = now
          kind = "sync"
        end
        DayMark.create!(user: user, local_date: date, reached_at: reached, source: kind)
        written += 1
      rescue Hackatime::Client::Error, ActiveRecord::RecordNotUnique
        next
      end
      written
    end
  end
end
