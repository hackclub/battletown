module Dashboard
  # The streaks as the stage's corner shows them (dashboard/_streak), under the gear where the free sticker's bar was.
  # The 15-minute streak is the game's own, not a second definition: the days come from Dashboard::Streaks (the settled daily_results
  # rows, the closed days not settled yet folded through Game::StreakCalculator, and today once it reaches the mark), and the mark is
  # streaks.quick_minutes. Everything comes from what the presenter has already read for the page: no query of its own. The coin bonus
  # the streak drives (Game::BonusRamp) is deliberately not mentioned here: the dashboard keeps to plain time (see dashboard_test.rb).
  #
  #   * state: :done (today reached the mark), :at_risk (a streak to lose, today not reached, the freeze spent and it is
  #     AT_RISK_FROM_HOUR or later on the player's own clock), :frozen (the freeze covered the last closed day), :alive
  #     (a streak to keep), :broken (the last closed day ended a streak) or :start (no streak).
  #   * The `goal` part is the player's own daily-goal streak (Game::DailyGoals): today's minutes toward the goal in effect TODAY,
  #     the streak of days that met their own goal, and the change saved for tomorrow (a change never moves today's goal). A
  #     personal tracker: no bonus, no freeze, nothing awarded on it.
  #   * Nil for a player with no Hackatime connection and nothing to show yet: the Connect Hackatime step is what to do first.
  class Streak
    # The player's own daily-goal streak: what the corner's second half says.
    Goal = Data.define(:title, :minutes_goal, :days, :days_text, :met, :progress_value, :progress_text, :progress_words, :note, :best_text,
                       :upcoming_minutes, :upcoming_text)

    View = Data.define(:state, :days, :days_text, :title, :today_met, :minutes, :target_minutes, :progress_value, :progress_text,
                       :progress_words, :note, :best_text, :goal) do
      # Whether there is a streak to show beside the free sticker while it is still on offer (a running one, or today's day one).
      def running? = days.positive?
    end

    # From this hour of the player's own local day, a streak that today could still end is called at risk.
    AT_RISK_FROM_HOUR = 18

    def self.for(presenter) = new(presenter).view

    def initialize(presenter)
      @presenter = presenter
    end

    def view
      snap = @presenter.streak_snapshot
      return if hidden?(snap)

      mark = config.quick_seconds / 60
      minutes = snap.today_seconds / 60
      days = snap.quick_days
      state = state_for(snap)
      View.new(state: state, days: days, days_text: Presenter.days_text(days), title: "#{mark}-min streak", today_met: snap.quick_today_met,
               minutes: minutes, target_minutes: mark, progress_value: [ minutes, mark ].min,
               progress_text: snap.quick_today_met ? "#{minutes} min today" : "#{minutes} of #{mark} min today",
               progress_words: "#{[ minutes, mark ].min} of #{mark} minutes today",
               note: note(state, snap, mark),
               best_text: (snap.best_quick > days ? "Best: #{Presenter.days_text(snap.best_quick)}" : nil),
               goal: goal(snap, minutes))
    end

    private

    def config = Game::Config.current

    def goal(snap, minutes)
      target = snap.own_goal_minutes
      days = snap.own_days
      upcoming = @presenter.daily_goals.upcoming(after: @presenter.today_date)
      Goal.new(title: "#{target}-min goal streak", minutes_goal: target, days: days, days_text: Presenter.days_text(days), met: snap.own_today_met,
               progress_value: [ minutes, target ].min, progress_text: snap.own_today_met ? "#{minutes} min today" : "#{minutes} of #{target} min today",
               progress_words: "#{[ minutes, target ].min} of #{target} minutes today",
               note: goal_note(snap, target, minutes),
               best_text: (snap.best_own > days ? "Best: #{Presenter.days_text(snap.best_own)}" : nil),
               upcoming_minutes: upcoming&.minutes,
               upcoming_text: (upcoming && "From tomorrow your goal is #{upcoming.minutes} min a day."))
    end

    def goal_note(snap, target, minutes)
      return "Goal met today." if snap.own_today_met

      "#{[ target - minutes, 1 ].max} more min for today's goal."
    end

    def hidden?(snap)
      @presenter.hackatime.state == :not_connected && snap.quick_days.zero? && snap.today_seconds.zero? && !snap.just_broken
    end

    def state_for(snap)
      return :done if snap.quick_today_met

      if snap.carried_quick.positive?
        return :at_risk if !snap.freeze_ready && late?
        return :frozen if snap.last_day_frozen

        return :alive
      end
      snap.just_broken ? :broken : :start
    end

    # The player's own clock, in their zone (Hours::Days), never the staff time zone.
    def late? = @presenter.now.in_time_zone(Hours::Days.zone(@presenter.user.time_zone)).hour >= AT_RISK_FROM_HOUR

    def note(state, snap, mark)
      left = [ ((config.quick_seconds - snap.today_seconds) / 60.0).ceil, 1 ].max
      case state
      when :done then "Today counts. See you tomorrow."
      when :at_risk then "Ends at midnight. Code #{left} more min."
      when :frozen then "Your freeze saved it. Code today."
      when :alive then "Code #{left} more min to keep it."
      when :broken then "Streak ended. Start a new one today."
      else "Code #{mark} min in a day to start one."
      end
    end
  end
end
