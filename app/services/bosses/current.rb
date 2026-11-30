module Bosses
  # Which boss is live. Bosses never overlap, so there is at most one at any instant; `:none` between bosses, before the first and
  # after the last. A boss is live from the start of its window to the end of it (Boss#window: its scheduled Friday 00:00 UTC, or
  # the instant it spawned early, up to its Thursday's end or the instant its successor spawned), the same rule Bosses::Damage uses
  # to put a ship on a boss, so a card never shows a boss other than the one a ship just landed on. A defeated boss is still "live"
  # (on the stage, down) until its window ends.
  module Current
    module_function

    # The boss live at the start (00:00 UTC) of a UTC date. For a boss that started on schedule this is the boss whose week it is.
    def for(date) = Boss.without_art_content.live_at(date.in_time_zone("UTC")).first || :none

    # The boss live at an instant.
    def at(now = Time.current) = Boss.without_art_content.live_at(now).first || :none

    # What a page shows for a UTC date: the boss live right now, else (when none is) the one that ended within the afterglow, else nil.
    # `today` is the page's UTC date; the instant is `now` when it falls on that date (tests and screens pass only a date: they get that
    # date's start, which finds a boss that started on schedule exactly as the old date lookup did).
    def stage_boss(today: nil, now: Time.current)
      today ||= Hours::Days.today("UTC", now: now)
      instant = now.utc.to_date == today ? now : today.in_time_zone("UTC")
      Boss.without_art_content.live_at(instant).first ||
        Boss.without_art_content.where(ends_on: (today - Config.current.afterglow_days)...today).order(ends_on: :desc).first
    end
  end
end
