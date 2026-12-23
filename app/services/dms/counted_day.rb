module Dms
  # "Did this local day count?": the one definition the ported DMs share. A day counts when it is a streak day: the day's coding reached the
  # streak's quick mark (game.yml streaks.quick_minutes, 15) and, for a day after a counted one, did so after the cooldown (streaks.cooldown_hours). It is
  # read the way the dashboard reads it, so a DM and the dashboard never disagree:
  #
  #   - a settled day (a daily_results row): that row's quick_met;
  #   - a day not settled yet (today, or yesterday inside the grace period): Dashboard::Streaks for that date, which folds the live ledger and DayMark rows.
  #
  # Reads the database only (no Hackatime call, no GitHub call).
  module CountedDay
    module_function

    def counted?(user, date, config: Game::Config.current)
      return false if Hours::Totals.seconds_for_date(user, date) < config.quick_seconds

      row = DailyResult.find_by(user_id: user.id, local_date: date)
      return row.quick_met if row
      return false if DailyResult.where(user_id: user.id, local_date: date..).exists? # a gap in the settled days: nothing reliable to say

      Dashboard::Streaks.call(user: user, today: date, config: config).quick_today_met
    end

    # True on the player's first counted day ever: `date` counts and no settled day before it did. A veteran (history in daily_results) is never "first".
    def first_ever?(user, date, config: Game::Config.current)
      return false if DailyResult.where(user_id: user.id, quick_met: true, local_date: ...date).exists?

      counted?(user, date, config: config)
    end
  end
end
