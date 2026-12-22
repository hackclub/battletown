module Game
  # A date's Hackatime window is frozen the first time it is fetched (Hackatime::DayWindows), so after a move east the new zone's midnight can
  # pass while the old window is still taking time. Such a date is not over: nothing may settle it (or count it as missed) yet. For someone who
  # never changed zone a window ends at the local midnight, so these rules change nothing. A zone only changes through something that records
  # `time_zone_source`, so without one there is nothing to look up.
  module OpenDates
    module_function

    # The earliest date whose window is not yet `grace_seconds` past its end at `now`, or nil.
    def first_unfinished(user, now:, grace_seconds: Config.current.grace_seconds)
      return if user.time_zone_source.nil?

      windows(user).where("ends_at > ?", now - grace_seconds).minimum(:local_date)
    end

    # The date whose window is taking time at `now`, or nil.
    def taking_time(user, now:)
      return if user.time_zone_source.nil?

      windows(user).where("starts_at <= ? AND ends_at > ?", now, now).minimum(:local_date)
    end

    def windows(user) = HackatimeDayWindow.where(user_id: user.id).where("ends_at > starts_at")
  end
end
