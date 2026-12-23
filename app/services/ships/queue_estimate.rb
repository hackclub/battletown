# What a player sees on their own waiting ship's page: how long it has waited, its place in the review queue, and (when the recent pace allows) the
# date a review is expected. It is deliberately the one place a review-time estimate is shown (PR 341 removed them elsewhere).
#
# Place: the order reviewers actually work in. "Review next" (Ships::Claim.next_for) takes the oldest waiting ship, `submitted_at` then `id`. A ship
# sent back (changes_needed) is not waiting, and shipping it again makes a NEW row with a new `submitted_at`, so it queues from the back, exactly as the
# admin queue treats it. Every waiting ship counts for place, whoever sent it; only the number ever leaves here, no name or project.
#
# Date: the reviews done in the last 7 days (Ships::ReviewStats) give a pace of reviews per open day. place / pace is the open days still needed, and
# the date is that many days from today, where each day of Hack Club HQ's closure (CLOSURE) counts as no progress: the date is never inside it.
# Under MINIMUM_RECENT_REVIEWS reviews in the week there is no date, only the wait and the place.
module Ships
  module QueueEstimate
    # Hack Club HQ is closed Dec 25 2026 to Jan 3 2027 inclusive and reopens Jan 4 2027. Reviews pause.
    CLOSURE = (Date.new(2026, 12, 25)..Date.new(2027, 1, 3)).freeze
    MINIMUM_RECENT_REVIEWS = 5

    Estimate = Data.define(:waiting_for, :place, :expected_on)

    module_function

    # nil unless the ship is waiting for review. `stats` is a Ships::ReviewStats::Snapshot (cached) unless given.
    def for(ship, now: Time.current, stats: nil)
      return nil unless ship.status_submitted? && ship.submitted_at

      place = place(ship)
      stats ||= ReviewStats.snapshot
      Estimate.new(waiting_for: [ now - ship.submitted_at, 0 ].max.to_i, place: place,
                   expected_on: expected_on(place, stats.decided_7d_count, AdminClock.today(now)))
    end

    # 1 for the ship the next reviewer would open.
    def place(ship)
      Ship.waiting.where("ships.submitted_at < :at OR (ships.submitted_at = :at AND ships.id < :id)", at: ship.submitted_at, id: ship.id).count + 1
    end

    # The date `place` reviews will have been done, at the pace of `recent_reviews` over the last RECENT_DAYS days, or nil when that is too few.
    def expected_on(place, recent_reviews, today)
      return nil if recent_reviews.to_i < MINIMUM_RECENT_REVIEWS

      open_days = (today - (ReviewStats::RECENT_DAYS - 1)..today).count { |day| !closed?(day) }
      return nil if open_days.zero?

      days_needed = (place * open_days.to_f / recent_reviews).ceil
      date = today
      days_needed.times do
        date += 1
        date += 1 while closed?(date)
      end
      date
    end

    def closed?(date) = CLOSURE.cover?(date)
  end
end
