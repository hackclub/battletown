module Dashboard
  # The streak picture the dashboard needs, worked out from the user's settled days (daily_results) plus the days that
  # have closed but are not settled yet (the grace period, or a settle that failed) plus today so far.
  #
  # Settled days are never recomputed: the last stored row carries the streak state forward. Any later closed days are
  # folded through the pure Game::StreakCalculator from the live hours ledger, one date range query in all. Today is
  # NOT folded (it is not over): it only adds one to a streak if it has already reached the mark.
  #
  # The live day ("today so far") is today, or the day after the last settled one when that is later: after a move west
  # by more than the grace period, the new zone's today can be a date that has already settled. That date is final (its
  # row already counts it) and new hours land on the next date, so the next date is the live one.
  #
  # `just_broken`: the last closed day (the one before the live day) took a 15-minute streak that was alive back to 0. Read from the
  # same rows (the last two stored ones, still one query), so it costs nothing more.
  #
  # The `own_*` values are the personal daily-goal streak (Game::DailyGoals: the goal the player chose for each day, the game's
  # goal when none): `own_goal_minutes` is the goal of the live day, the closed days not settled yet are folded against their own
  # goals, and settled days keep the goal they were settled with. `goals:` is the presenter's Game::DailyGoals (read once a page).
  #
  # Reads only the given user's own rows. Returns a Snapshot of plain values.
  class Streaks
    Snapshot = Data.define(:today_seconds, :carried_quick, :carried_goal, :quick_today_met, :goal_today_met,
                           :best_quick, :best_goal, :freeze_ready, :freeze_used_on, :last_day_frozen, :just_broken,
                           :own_goal_minutes, :carried_own, :own_today_met, :best_own) do
      # Streak day counts as they stand now: today counts once it has reached its mark.
      def quick_days = carried_quick + (quick_today_met ? 1 : 0)

      def goal_days = carried_goal + (goal_today_met ? 1 : 0)

      def own_days = carried_own + (own_today_met ? 1 : 0)
    end

    def self.call(user:, today:, config: Game::Config.current, goals: nil)
      new(user: user, today: today, config: config, goals: goals || Game::DailyGoals.for(user, config: config)).call
    end

    def initialize(user:, today:, config:, goals:)
      @user = user
      @today = today
      @config = config
      @goals = goals
    end

    def call
      rows = DailyResult.where(user_id: @user.id)
      before_last, last = [ nil, *rows.chronological.last(2) ].last(2)
      best_quick, best_goal, freeze_on, best_own = rows.pick(Arel.sql("MAX(streak_15)"), Arel.sql("MAX(goal_streak)"),
                                                             Arel.sql("MAX(local_date) FILTER (WHERE freeze_used)"),
                                                             Arel.sql("MAX(COALESCE(personal_goal_streak, goal_streak))"))
      state = last&.streak_state || Game::StreakCalculator.initial_state(config: @config)
      first = last ? last.local_date + 1 : Hours::Days.first_counted_date(@user)
      live = [ @today, (last.local_date + 1 if last) ].compact.max
      seconds = Hours::Totals.seconds_by_date(@user, [ first, live ].min..live)
      last_frozen = !last.nil? && last.local_date == live - 1 && last.freeze_used
      just_broken = !last.nil? && last.local_date == live - 1 && last.streak_15.zero? && before_last&.streak_15.to_i.positive?

      (first...live).each do |date|
        alive = state.streak_15.positive?
        result = Game::StreakCalculator.step(state, seconds.fetch(date, 0), config: @config, own_goal_seconds: @goals.seconds_on(date))
        just_broken = alive && result.state.streak_15.zero?
        state = result.state
        best_quick = [ best_quick.to_i, state.streak_15 ].max
        best_goal = [ best_goal.to_i, state.goal_streak ].max
        best_own = [ best_own.to_i, state.own_goal_streak ].max
        freeze_on = date if result.freeze_used
        last_frozen = result.freeze_used
      end

      today_seconds = seconds.fetch(live, 0)
      own_goal_minutes = @goals.minutes_on(live)
      snapshot = Snapshot.new(today_seconds: today_seconds, carried_quick: state.streak_15, carried_goal: state.goal_streak,
                              quick_today_met: today_seconds >= @config.quick_seconds, goal_today_met: today_seconds >= @config.goal_seconds,
                              best_quick: best_quick.to_i, best_goal: best_goal.to_i, freeze_ready: state.freeze_available,
                              freeze_used_on: freeze_on, last_day_frozen: last_frozen, just_broken: just_broken,
                              own_goal_minutes: own_goal_minutes, carried_own: state.own_goal_streak,
                              own_today_met: today_seconds >= own_goal_minutes * 60, best_own: best_own.to_i)
      snapshot.with(best_quick: [ snapshot.best_quick, snapshot.quick_days ].max, best_goal: [ snapshot.best_goal, snapshot.goal_days ].max,
                    best_own: [ snapshot.best_own, snapshot.own_days ].max)
    end
  end
end
