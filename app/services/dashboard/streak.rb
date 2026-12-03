module Dashboard
  # The streaks as the stage's corner shows them (dashboard/_streak), under the gear where the free sticker's bar was.
  # The 15-minute streak is the game's own, not a second definition: the days come from Dashboard::Streaks (the settled daily_results
  # rows, the closed days not settled yet folded through Game::StreakCalculator, and today once it reaches the mark), and the mark is
  # streaks.quick_minutes. Everything comes from what the presenter has already read for the page: no query of its own.
  #
  # The coin bonus the streak drives is said here and only here (the rest of the dashboard keeps to plain time): the percent a day
  # reaching the mark today earns (Presenter#active_bonus_bps: Game::BonusRamp for that streak day, raised to the welcome-back floor
  # when Game::ReturningBoost says today is in a window). It is said as what the code pays: a percent on the coins for that day's
  # hours, credited by Coins::ApproveShip only when a ship holding them is approved after the day has closed (settled), never on
  # coding alone, and never on a day the freeze covered.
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
                       :upcoming_minutes, :upcoming_text, :upcoming_short)

    View = Data.define(:state, :days, :days_text, :title, :today_met, :minutes, :target_minutes, :progress_value, :progress_text,
                       :progress_words, :note, :note_short, :best_text, :bonus_text, :bonus_short, :goal) do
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
               note: note(state, snap, mark), note_short: note_short(state, snap, mark),
               bonus_text: bonus_text(state, mark), bonus_short: bonus_short,
               best_text: (snap.best_quick > days ? "Best: #{Presenter.days_text(snap.best_quick)}" : nil),
               goal: goal(snap, minutes))
    end

    private

    def config = Game::Config.current

    def percent(bps) = Presenter.percent_text(bps)

    # What the bonus is paid on, said the same way in every state. Coins::ApproveShip pays it only on a SETTLED day (Game::Settle: local midnight
    # plus streaks.grace_hours), so a ship approved before then (the first hours after midnight included) earns none for today: the wait is said.
    def paid_on
      grace = config.grace_seconds / 3600
      settles = grace.zero? ? "at midnight" : "#{grace} #{grace == 1 ? 'hour' : 'hours'} after midnight"
      "on today's hours when you ship them (approved after today settles, #{settles})"
    end

    # One line, wide screens: the percent today earns, how, and (once today counts) what keeping it tomorrow earns. Nil when the ramp pays nothing.
    def bonus_text(state, mark)
      bps = @presenter.active_bonus_bps
      return if bps.zero?

      today = "+#{percent(bps)} bonus coins #{paid_on}."
      case state
      when :done
        next_bps = @presenter.next_bonus_bps
        "#{today}#{" Keep it tomorrow for +#{percent(next_bps)}." if next_bps > bps}"
      when :frozen then "The freeze day earned no bonus. Hit #{mark} min for #{today}"
      when :start, :broken then "Hit #{mark} min to start a streak: #{today}"
      else "Hit #{mark} min for #{today}"
      end
    end

    # The same percent in a few words, for a phone (one line in the narrow plate; the line above says what today still needs).
    def bonus_short
      bps = @presenter.active_bonus_bps
      return if bps.zero?

      "+#{percent(bps)} ship bonus"
    end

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
               upcoming_text: (upcoming && "From tomorrow your goal is #{upcoming.minutes} min a day."),
               upcoming_short: (upcoming && "Tomorrow: #{upcoming.minutes} min."))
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

    def minutes_left(snap) = [ ((config.quick_seconds - snap.today_seconds) / 60.0).ceil, 1 ].max

    # The same line in a few words, for a phone: one line in the narrow plate, so the top row never pushes the boss off the screen.
    def note_short(state, snap, mark)
      case state
      when :done then "Today counts."
      when :at_risk then "Ends at midnight."
      when :frozen then "Freeze saved it."
      when :alive then "#{minutes_left(snap)} min to go."
      when :broken then "Streak ended."
      else "#{mark} min starts it."
      end
    end

    def note(state, snap, mark)
      left = minutes_left(snap)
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
