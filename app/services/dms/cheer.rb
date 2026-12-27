module Dms
  # The cheer, ported from Save Point (its best DM: 69% of players built again the next day). A delight-lane candidate for the decider (Dms::Pacing): once the player's day
  # counts (CountedDay: the day reached the streak's 15-minute mark, so it is a streak day) AND it is a notable day, one cheer is due for that local day. Notable
  # days only (proposal question 1): the first day the player's own daily goal is met, a streak milestone (3, 7, 14, 21 days, then every 7) and coming back after
  # 7 or more days away. Routine goal days get no cheer; the dashboard celebrates those. Two wordings: progress (where
  # they stand toward the prize) and streak (the streak, and what the next day is worth), split by the engine.
  #
  # It is an A/B test, cheer against no cheer: the message is seeded with a 50% holdout, and the held-out half gets no DM. The holdout row is made by the
  # engine the same way for everyone, so every filter below runs BEFORE the offer: both arms are filtered alike.
  #
  # Rules:
  #   - one per local day (subject "cheer:<date>"); no cooldown, so a real next-day cheer is never held back. A cheer never goes out alone when anything else is
  #     due: the decider folds it into that message as its first line;
  #   - the copy says nothing about the day ("today") because the dispatcher may hold the DM until quiet hours end;
  #   - on a player's first counted day ever the "first session" milestone speaks instead (when that message is on), so nobody gets two DMs for one moment;
  #   - `vars["date"]` is kept for Dms::Conversions (converted when the next local day counts too).
  module Cheer
    KEY = "cheer".freeze

    module_function

    # A Dms::Pacing::Candidate (or nil). `state` is a Dms::Pacing::State.
    def candidate(state)
      user = state.user
      return nil unless user&.onboarded?

      today = state.today
      subject = "#{KEY}:#{today.iso8601}"
      return nil if Engine.check(user: user, key: KEY, subject_key: subject, now: state.now).last
      return nil unless CountedDay.counted?(user, today)
      return nil if Milestones.speaks_instead?(user, today)

      reason = notable(state, today)
      return nil unless reason

      Pacing::Candidate.build(key: KEY, lane: "delight", need: :delight, subject_key: subject, vars: vars(user, today).merge(reason: reason.to_s),
                              buttons_vars: { dashboard_url: Notifications::Links.dashboard }, idle_only: true, meta: { "reason" => reason.to_s, "quiet_ok" => reason == :first_goal })
    end

    # Why today deserves a cheer (:first_goal, :streak_milestone or :comeback), or nil on a routine day.
    def notable(state, today)
      return :first_goal if first_goal_day?(state, today)
      return :streak_milestone if milestone?(state.streak.quick_days, state.config)

      :comeback if comeback?(state.user, today, state.config)
    end

    def first_goal_day?(state, today)
      return false unless state.goal_met?

      DailyResult.where(user_id: state.user.id, local_date: ...today).where("goal_met OR COALESCE(personal_goal_streak, 0) > 0").none?
    end

    def milestone?(days, config)
      return true if config.cheer_milestones.include?(days)

      last = config.cheer_milestones.max.to_i
      days > last && config.cheer_every.positive? && ((days - last) % config.cheer_every).zero?
    end

    def comeback?(user, today, config)
      last = DailyResult.where(user_id: user.id, quick_met: true, local_date: ...today).maximum(:local_date)
      last.present? && today - last >= config.cheer_comeback_days
    end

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
