module Dms
  # The cheer, ported from Save Point (its best DM: 69% of players built again the next day). An after-sync step: the first sync that sees the player's day
  # count (CountedDay: the day reached the streak's 15-minute mark, so it is a streak day) offers one cheer for that local day. Two wordings: progress (where
  # they stand toward the prize) and streak (the streak, and what the next day is worth), split by the engine.
  #
  # It is an A/B test, cheer against no cheer: the message is seeded with a 50% holdout, and the held-out half gets no DM. The holdout row is made by the
  # engine the same way for everyone, so every filter below runs BEFORE the offer: both arms are filtered alike.
  #
  # Rules:
  #   - one per local day (subject "cheer:<date>"); a cheer is not part of the engine's global caps (counts_toward_caps is off: it is earned) and has no
  #     cooldown, so a real next-day cheer is never held back;
  #   - the copy says nothing about the day ("today") because the dispatcher may hold the DM until quiet hours end;
  #   - on a player's first counted day ever the "first session" milestone speaks instead (when that message is on), so nobody gets two DMs for one moment;
  #   - `vars["date"]` is kept for Dms::Conversions (converted when the next local day counts too).
  module Cheer
    KEY = "cheer".freeze

    module_function

    # The DmSend (or nil, as Engine.offer does).
    def call(user, now: Time.current)
      return nil unless user&.onboarded?

      today = Hours::Days.today(user.time_zone, now: now)
      subject = "#{KEY}:#{today.iso8601}"
      _message, reason = Engine.check(user: user, key: KEY, subject_key: subject, now: now)
      return nil if reason
      return nil unless CountedDay.counted?(user, today)
      return nil if Milestones.speaks_instead?(user, today)

      Engine.offer(user: user, key: KEY, subject_key: subject, vars: vars(user, today), buttons_vars: { dashboard_url: Notifications::Links.dashboard }, now: now)
    end

    # What the two wordings fill in. Every value is always there, so every variant renders for every player.
    def vars(user, today)
      snapshot = Dashboard::Streaks.call(user: user, today: today)
      days = [ snapshot.quick_days, 1 ].max
      next_day = days + 1
      {
        date: today.iso8601,
        minutes: snapshot.today_seconds / 60,
        minutes_text: Words.count(snapshot.today_seconds / 60, "minute"),
        progress_line: Progress.line(user),
        streak_line: days == 1 ? "That's day 1 of a new streak." : "That's #{days} days in a row.",
        next_day: next_day,
        next_bonus: Dashboard::Presenter.percent_text(Game::BonusRamp.bps(next_day)),
        next_bonus_text: Words.with_article(Dashboard::Presenter.percent_text(Game::BonusRamp.bps(next_day)))
      }
    end
  end
end
