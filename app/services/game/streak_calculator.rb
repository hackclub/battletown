module Game
  # The streak rules as one pure transition per settled local day.
  #
  # 15-minute streak (`streak_15`): a day counts at >= quick_seconds. It drives the bonus ramp. A missed day resets it
  # to 0 unless the single freeze is available and there is a streak to protect: then the day is "frozen" (the streak
  # is kept, it does not increment, no bonus). The freeze is re-earned after `freeze_regen_days` consecutive qualifying
  # days since it was used (cap 1).
  #
  # Daily-goal streak (`goal_streak`): a day counts at >= goal_seconds, the game's goal. Only a counter: no bonus, no
  # freeze, a miss resets it. `goal_met` (stored on daily_results) is what the weekly merch track awards on, so it always
  # stays on the game's goal.
  #
  # Personal daily-goal streak (`own_goal_streak`): the same rule against the player's own daily goal, their pace
  # (`own_goal_seconds`, User#daily_goal_minutes; the game's goal when they chose none). A personal tracker only: nothing is
  # awarded on it. A state built without it (a row settled before players could choose) carries its goal_streak, since
  # the player's goal was the game's then.
  module StreakCalculator
    State = Data.define(:streak_15, :goal_streak, :freeze_available, :days_since_freeze, :own_goal_streak) do
      def initialize(streak_15:, goal_streak:, freeze_available:, days_since_freeze:, own_goal_streak: nil)
        super(streak_15: streak_15, goal_streak: goal_streak, freeze_available: freeze_available, days_since_freeze: days_since_freeze,
              own_goal_streak: own_goal_streak.nil? ? goal_streak : own_goal_streak)
      end
    end
    Day = Data.define(:raw_seconds)
    Result = Data.define(:state, :quick_met, :goal_met, :freeze_used, :bonus_bps, :own_goal_met)

    module_function

    def initial_state(config: Config.current)
      State.new(streak_15: 0, goal_streak: 0, freeze_available: config.freeze_starts_available, days_since_freeze: 0)
    end

    # `day` is a Day or the day's raw coded seconds (negative or nil count as 0). `own_goal_seconds` is the player's own goal
    # for that day (the game's goal by default).
    def step(state, day, config: Config.current, own_goal_seconds: nil)
      raw = (day.is_a?(Day) ? day.raw_seconds : day).to_i.clamp(0..)
      quick_met = raw >= config.quick_seconds
      goal_met = raw >= config.goal_seconds
      goal_streak = goal_met ? state.goal_streak + 1 : 0
      own_goal_met = raw >= (own_goal_seconds || config.goal_seconds)
      goals = { goal_streak: goal_streak, own_goal_streak: own_goal_met ? state.own_goal_streak + 1 : 0 }

      if quick_met
        streak = state.streak_15 + 1
        available, since = regenerate(state, config)
        next_state = State.new(streak_15: streak, freeze_available: available, days_since_freeze: since, **goals)
        Result.new(state: next_state, quick_met: true, goal_met: goal_met, freeze_used: false, bonus_bps: BonusRamp.bps(streak, config: config),
                   own_goal_met: own_goal_met)
      elsif state.streak_15.positive? && state.freeze_available
        next_state = State.new(streak_15: state.streak_15, freeze_available: false, days_since_freeze: 0, **goals)
        Result.new(state: next_state, quick_met: false, goal_met: goal_met, freeze_used: true, bonus_bps: 0, own_goal_met: own_goal_met)
      else
        next_state = State.new(streak_15: 0, freeze_available: state.freeze_available, days_since_freeze: 0, **goals)
        Result.new(state: next_state, quick_met: false, goal_met: goal_met, freeze_used: false, bonus_bps: 0, own_goal_met: own_goal_met)
      end
    end

    # Folds `step` over days in date order (each a Day or raw seconds) and returns one Result per day. The player's own goal
    # is the game's for every day here.
    def replay(days, state: nil, config: Config.current)
      state ||= initial_state(config: config)
      days.map do |day|
        result = step(state, day, config: config)
        state = result.state
        result
      end
    end

    # A qualifying day while the freeze is spent counts toward re-earning it.
    def regenerate(state, config)
      return [ true, 0 ] if state.freeze_available

      since = state.days_since_freeze + 1
      since >= config.freeze_regen_days ? [ true, 0 ] : [ false, since ]
    end
    private_class_method :regenerate
  end
end
