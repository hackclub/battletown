module Ships
  # How long a ship usually waits for a decision, as words for the player ("usually about 2 days"), from the middle wait AdminOverview already computes
  # (sent in to decided, over the last AdminOverview::DAYS days, real players only). Rounded to whole hours or days so it never promises a figure it
  # doesn't have. Nil with too little data (fewer than MIN_DECIDED ships decided in that time): the copy then says nothing about time. Cached for a
  # while: it is read on the ship page and the dashboard.
  module TypicalWait
    MIN_DECIDED = 5
    CACHE_FOR = 30.minutes

    module_function

    # "usually about 2 days", or nil.
    def text
      seconds = median_seconds
      seconds && phrase(seconds)
    end

    def median_seconds
      Rails.cache.fetch("ships/typical_wait", expires_in: CACHE_FOR) do
        today = AdminClock.today
        decision = AdminOverview.decision(today - (AdminOverview::DAYS - 1), today)
        decision.median_seconds if decision.median_seconds && decision.approved + decision.rejected >= MIN_DECIDED
      end
    end

    def phrase(seconds)
      hours = seconds / 3600.0
      return "usually under 2 hours" if hours < 2
      return "usually about #{hours.round} hours" if hours < 36

      days = [ (hours / 24).round, 2 ].max
      "usually about #{days} days"
    end
  end
end
