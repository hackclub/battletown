module Game
  # The player's own daily goal, by local date: the goal their personal daily-goal streak counts against (Game::StreakCalculator's
  # `own_goal_streak`). Everyone starts on the game's goal (streaks.goal_minutes); a change is saved as one daily_goals row that
  # starts on the player's NEXT local date, so it never moves today's goalposts or a day already played. Settled days keep the goal
  # they were settled with (daily_results.personal_goal_minutes), so nothing here is ever applied backwards.
  #
  # A personal tracker only: the merch track and anything else that awards on the daily goal read daily_results.goal_met, which is
  # always against the game's goal, so a low personal goal can never earn anything.
  #
  #   goals = Game::DailyGoals.for(user)   # one query: the player's changes, oldest first
  #   goals.minutes_on(date)               # 60, or what they chose for that date
  #   goals.upcoming(after: today)         # the change saved for tomorrow, or nil
  #   Game::DailyGoals.change(user, "30")  # => Change(ok: true, minutes: 30, starts_on: tomorrow)
  class DailyGoals
    Upcoming = Data.define(:starts_on, :minutes)
    Change = Data.define(:ok, :minutes, :starts_on, :error)

    def self.for(user, config: Config.current)
      new(DailyGoal.where(user_id: user.id).order(:personal_goal_starts_on).pluck(:personal_goal_starts_on, :personal_goal_minutes), config: config)
    end

    # Saves `minutes` (a whole number from streaks.goal_minutes_min to goal_minutes_max, as typed) as the player's goal from their next
    # local date. A change already saved for a later date (a pending one, or one left after a move to a zone further west) is replaced.
    def self.change(user, minutes, now: Time.current, config: Config.current)
      value = Integer(minutes.to_s.strip, 10, exception: false)
      unless value && config.goal_minutes_range.cover?(value)
        return Change.new(ok: false, minutes: value, starts_on: nil, error: "Pick a whole number of minutes from #{config.goal_minutes_min} to #{config.goal_minutes_max}.")
      end

      starts_on = Hours::Days.today(user, now: now) + 1
      save(user, starts_on, value)
      Change.new(ok: true, minutes: value, starts_on: starts_on, error: nil)
    end

    # Every value goes to the database as a bind (hash conditions and a model save), never into the SQL text, so the goal and its date are hidden
    # in a debug SQL log (filter_parameters: :personal_goal) and in an error's message. A second save the same day overwrites that day's row; two
    # saves racing for the same new row meet the unique index, and the loser retries once and updates the winner's row.
    def self.save(user, starts_on, minutes, attempts: 2)
      DailyGoal.transaction(requires_new: true) do
        DailyGoal.where(user_id: user.id, personal_goal_starts_on: (starts_on + 1)..).delete_all
        goal = DailyGoal.find_or_initialize_by(user_id: user.id, personal_goal_starts_on: starts_on)
        goal.update!(personal_goal_minutes: minutes)
      end
    rescue ActiveRecord::RecordNotUnique
      attempts -= 1
      raise if attempts.zero?

      retry
    end
    private_class_method :save

    # `rows` are [starts_on, minutes] pairs, oldest first.
    def initialize(rows, config: Config.current)
      @rows = rows.sort_by(&:first).freeze
      @config = config
    end

    def minutes_on(date)
      row = @rows.reverse_each.find { |starts_on, _| starts_on <= date }
      row ? row.last : @config.goal_minutes
    end

    def seconds_on(date) = minutes_on(date) * 60

    # The first change that starts after `after` (what the player saved for tomorrow), or nil when none differs from the goal they have then.
    def upcoming(after:)
      starts_on, minutes = @rows.find { |date, _| date > after }
      return unless starts_on && minutes != minutes_on(after)

      Upcoming.new(starts_on: starts_on, minutes: minutes)
    end
  end
end
