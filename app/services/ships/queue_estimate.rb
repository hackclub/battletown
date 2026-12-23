# What a player sees on their own waiting ship's page: how long it has waited, its place in the review queue, and (when the recent pace allows) the
# date a review is expected. It is deliberately the one place a review-time estimate is shown (PR 341 removed them elsewhere).
#
# Place: the order reviewers actually work in. "Review next" (Ships::Claim.next_for) takes the oldest waiting ship, `submitted_at` then `id`. A ship
# sent back (changes_needed) is not waiting, and shipping it again makes a NEW row with a new `submitted_at`, so it queues from the back, exactly as the
# admin queue treats it. Every waiting ship counts for place, whoever sent it; only the number ever leaves here, no name or project.
#
# Date: the reviews done in the last 7 days (ships decided, by measured people) give a pace of reviews per open day. place / pace is the open days still needed, and
# the date is that many days from today, where each day of Hack Club HQ's closure (CLOSURE) counts as no progress: the date is never inside it.
# Under MINIMUM_RECENT_REVIEWS reviews in the week there is no date, only the wait and the place.
module Ships
  module QueueEstimate
    # Hack Club HQ is closed Dec 25 2026 to Jan 3 2027 inclusive and reopens Jan 4 2027. Reviews pause.
    CLOSURE = (Date.new(2026, 12, 25)..Date.new(2027, 1, 3)).freeze
    MINIMUM_RECENT_REVIEWS = 5
    RECENT_DAYS = 7
    DECIDED = %w[approved rejected changes_needed].freeze
    CACHE_FOR = 5.minutes

    Estimate = Data.define(:waiting_for, :place, :expected_on)

    module_function

    # nil unless the ship is waiting for review. `recent_reviews` is the count of reviews in the last RECENT_DAYS days (cached) unless given.
    def for(ship, now: Time.current, recent_reviews: nil)
      return nil unless ship.status_submitted? && ship.submitted_at

      place = place(ship)
      recent_reviews ||= recent_reviews_count(now)
      Estimate.new(waiting_for: [ now - ship.submitted_at, 0 ].max.to_i, place: place,
                   expected_on: expected_on(place, recent_reviews, AdminClock.today(now)))
    end

    # Ships decided (approved, rejected or changes_needed) over the last RECENT_DAYS Eastern days, by measured people (staff, simulated players
    # and listed testers are out). One count, cached CACHE_FOR; the key carries the day so a stale count never crosses midnight.
    def recent_reviews_count(now = Time.current)
      today = AdminClock.today(now)
      Rails.cache.fetch("queue-estimate/recent-reviews/#{AdminClock.zone_name}/#{today}", expires_in: CACHE_FOR) do
        window = AdminClock.midnight(today - (RECENT_DAYS - 1))...AdminClock.midnight(today + 1)
        Ship.where(user_id: User.analytics_included.select(:id), status: DECIDED, reviewed_at: window).count
      end
    end

    # 1 for the ship the next reviewer would open.
    def place(ship)
      Ship.waiting.where("ships.submitted_at < :at OR (ships.submitted_at = :at AND ships.id < :id)", at: ship.submitted_at, id: ship.id).count + 1
    end

    # The date `place` reviews will have been done, at the pace of `recent_reviews` over the last RECENT_DAYS days, or nil when that is too few.
    def expected_on(place, recent_reviews, today)
      return nil if recent_reviews.to_i < MINIMUM_RECENT_REVIEWS

      open_days = (today - (RECENT_DAYS - 1)..today).count { |day| !closed?(day) }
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
