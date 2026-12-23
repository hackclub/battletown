module Game
  # The streak rules as one pure transition per settled local day.
  #
  # 15-minute streak (`streak_15`): a day counts at >= quick_seconds. It drives the bonus ramp. A missed day resets it
  # to 0 unless the single freeze is available and there is a streak to protect: then the day is "frozen" (the streak
  # is kept, it does not increment, no bonus). The freeze is re-earned after `freeze_regen_days` consecutive qualifying
  # days since it was used (cap 1).
  #
  # Cooldown (`config.cooldown_seconds`, streaks.cooldown_hours): a day counts for the 15-minute streak only when its quick mark was reached
  # at least the cooldown after the previous COUNTED day's mark (`State#last_mark_at`), so coding at 11:45pm and again at 12:05am is one
  # streak day. The mark is the instant coding AFTER the cooldown ended reached 15 minutes (Hours::Marks works that out), so coding that runs
  # through the cooldown still counts the day once more coding follows it. A day that never reached its mark after the cooldown is a missed day like any other (the freeze rules are unchanged). Any time of
  # day is otherwise fine: the gap is between two marks, not a calendar rule. Either instant missing (a day settled before marks were
  # recorded, or the previous counted day has none) satisfies the gap. The goal streaks do not use the cooldown.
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
    State = Data.define(:streak_15, :goal_streak, :freeze_available, :days_since_freeze, :own_goal_streak, :last_mark_at) do
      def initialize(streak_15:, goal_streak:, freeze_available:, days_since_freeze:, own_goal_streak: nil, last_mark_at: nil)
        super(streak_15: streak_15, goal_streak: goal_streak, freeze_available: freeze_available, days_since_freeze: days_since_freeze,
              own_goal_streak: own_goal_streak.nil? ? goal_streak : own_goal_streak, last_mark_at: last_mark_at)
      end
    end
    # `mark_at` is the instant the day's coding after the cooldown ended reached the quick mark (a Time), nil when unknown. `blocked` says the
    # opposite is known: the day's total is at the mark but the coding after the cooldown is not, so the day cannot count.
    Day = Data.define(:raw_seconds, :mark_at, :blocked) do
      def initialize(raw_seconds:, mark_at: nil, blocked: false) = super
    end
    Result = Data.define(:state, :quick_met, :goal_met, :freeze_used, :bonus_bps, :own_goal_met)

    module_function

    def initial_state(config: Config.current)
      State.new(streak_15: 0, goal_streak: 0, freeze_available: config.freeze_starts_available, days_since_freeze: 0)
    end

    # `day` is a Day or the day's raw coded seconds (negative or nil count as 0). `own_goal_seconds` is the player's own goal
    # for that day (the game's goal by default).
    def step(state, day, config: Config.current, own_goal_seconds: nil)
      raw = (day.is_a?(Day) ? day.raw_seconds : day).to_i.clamp(0..)
      mark_at = day.mark_at if day.is_a?(Day)
      blocked = day.is_a?(Day) && day.blocked
      quick_met = raw >= config.quick_seconds && !blocked && cooldown_over?(state.last_mark_at, mark_at, config)
      goal_met = raw >= config.goal_seconds
      goal_streak = goal_met ? state.goal_streak + 1 : 0
      own_goal_met = raw >= (own_goal_seconds || config.goal_seconds)
      goals = { goal_streak: goal_streak, own_goal_streak: own_goal_met ? state.own_goal_streak + 1 : 0, last_mark_at: state.last_mark_at }

      if quick_met
        streak = state.streak_15 + 1
        available, since = regenerate(state, config)
        next_state = State.new(streak_15: streak, freeze_available: available, days_since_freeze: since, **goals.merge(last_mark_at: mark_at))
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

    # True when a day whose mark came at `mark_at` is clear of the cooldown after `last_mark_at`. Unknown instants never block.
    def cooldown_over?(last_mark_at, mark_at, config)
      return true if last_mark_at.nil? || mark_at.nil?

      mark_at >= last_mark_at + config.cooldown_seconds
    end

    # When the next streak day can start counting (the last counted mark plus the cooldown), or nil with no cooldown in effect. The
    # dashboard's "next day opens at" reads this; it may already be in the past.
    def cooldown_ends_at(state, config: Config.current)
      return nil if state.last_mark_at.nil? || config.cooldown_seconds.zero?

      state.last_mark_at + config.cooldown_seconds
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
