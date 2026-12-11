module Dashboard
  # The player's days, Monday first: the strip on the stage (three days back, today, three days ahead, then the prize cell) and the weeks of the calendar panel
  # (from the week of today through the week of the prize). It is not Game::Weeks (Friday to Thursday): a week here is the one on the wall.
  #
  # Every day is a Day, with a `state`:
  #
  #   :past         before today. `counted` is false before the first day that counts (the day they signed up): the cell is blank.
  #   :today
  #   :future       after today, up to the prize day (and the program's last day)
  #   :prize_day    the day the prize lands at the needed pace (Dashboard::PrizePlan#eta_date); only when that is by the program's last day
  #   :after        after the prize day, still inside the program: nothing more is needed
  #   :off_program  after the program's last day (Onboarding::DailyTime.ends_on); the days between the prize day and it are :after
  #
  # What a day shows:
  #
  #   * Worked time is the counted ledger (Hours::Totals.seconds_by_date), read once for the range from the earliest strip day to today.
  #   * `goal_met` is that time against the day's own goal. A settled day (a DailyResult row, read once for the same range) uses the goal it was settled with,
  #     `personal_goal_minutes`, else the game's goal for a row from before they were stored. A closed day not settled yet (the settling grace) uses the goal the settling
  #     will use (User#daily_goal_minutes), so the cell never flips when it settles. Today is judged the same way, against their own goal (Presenter#today); every future day's
  #     `needed_minutes` (and today's, as a hint) is what the prize needs (Dashboard::PrizePlan, Pace::Needed); without a prize, their own goal.
  #   * `quick_met` is the streak day: the settled row's, else the time against the streak's mark; today's is the presenter's (the cooldown included).
  #
  # One query in all, whatever the number of days (the ledger's seconds and the settled rows, joined). Nothing here is stored.
  class Calendar
    Day = Data.define(:date, :state, :seconds, :minutes_text, :needed_minutes, :goal_met, :quick_met, :today, :counted)

    # `label` is "This week" or "Next week" for the first two, `range_text` "Dec 7–13".
    Week = Data.define(:start_date, :end_date, :label, :range_text, :days)

    # `days` run up to the day before the prize day (or the week ahead without a prize), `prize` is the prize's own cell (a :prize_day Day), nil without a date for it.
    Strip = Data.define(:days, :prize)

    STRIP_BACK = 3
    STRIP_AHEAD = 3
    MAX_WEEKS = 13

    def initialize(presenter)
      @presenter = presenter
    end

    def today = presenter.today_date

    def week_start = today.beginning_of_week(:monday)

    # The day the prize lands, when that is inside the program (a prize that lands after its last day has no cell: it will not be reached in time).
    def prize_date
      return @prize_date if defined?(@prize_date)

      eta = plan&.eta_date
      @prize_date = eta if eta && (ends_on.nil? || eta <= ends_on)
    end

    def weeks
      @weeks ||= begin
        last = [ week_start + (MAX_WEEKS - 1) * 7, (prize_date || ends_on || today).beginning_of_week(:monday) ].min
        count = [ (last - week_start).to_i / 7, 0 ].max + 1
        (0...count).map { |index| week(week_start + index * 7, index) }
      end
    end

    def strip
      @strip ||= begin
        dates = ((today - STRIP_BACK)..(today + STRIP_AHEAD)).to_a
        dates = dates.select { |date| date <= today || date < prize_date } if prize_date
        dates = dates.select { |date| date <= today || date <= ends_on } if ends_on # no cells for days after the program's last day
        Strip.new(days: dates.map { |date| day(date) }, prize: (day(prize_date, prize: true) if prize_date))
      end
    end

    def day(date, prize: false)
      state = prize ? :prize_day : state_for(date)
      case state
      when :past then past_day(date)
      when :today then today_day
      when :future then future_day(date)
      else blank_day(date, state)
      end
    end

    private

    attr_reader :presenter

    def user = presenter.user

    def config = Game::Config.current

    def plan = presenter.prize_plan

    def ends_on = plan ? plan.needed.ends_on : Onboarding::DailyTime.ends_on

    def state_for(date)
      if date == today then :today
      elsif date < today then :past
      elsif date == prize_date then :prize_day
      elsif ends_on && date > ends_on then :off_program
      elsif prize_date && date > prize_date then :after
      else :future
      end
    end

    # The minutes a day from today on needs: what the prize needs, nil once it is reached, their own goal with no prize.
    def needed_minutes = plan ? plan.needed.minutes : presenter.today.goal_minutes

    # Today's goal: the same, or their own goal when the prize is already reached.
    def today_goal_minutes = needed_minutes || presenter.today.goal_minutes

    def week(start, index)
      finish = start + 6
      label = { 0 => "This week", 1 => "Next week" }[index]
      Week.new(start_date: start, end_date: finish, label: label, range_text: range_text(start, finish), days: (start..finish).map { |date| day(date) })
    end

    def range_text(from, to)
      return "#{from.strftime('%b')} #{from.day}–#{to.day}" if from.month == to.month

      "#{from.strftime('%b')} #{from.day} – #{to.strftime('%b')} #{to.day}"
    end

    def past_day(date)
      return blank_day(date, :past, counted: false) if date < Hours::Days.first_counted_date(user)

      seconds = seconds_by_date.fetch(date, 0)
      settled = results[date]
      goal = settled ? (settled.fetch(:goal) || config.goal_minutes) : user.daily_goal_minutes(config: config)
      quick = settled ? settled.fetch(:quick) : seconds >= config.quick_seconds
      Day.new(date: date, state: :past, seconds: seconds, minutes_text: minutes_text(seconds), needed_minutes: goal, goal_met: seconds >= goal * 60,
              quick_met: quick, today: false, counted: true)
    end

    # Today is judged against the player's own goal, the one it will be settled with at midnight (Game::Settle reads pace_minutes), so the cell never turns green or grey when the
    # day closes. `needed_minutes` is what the prize needs today, which can be more than their goal: a hint, never the verdict.
    def today_day
      seconds = presenter.today.seconds
      Day.new(date: today, state: :today, seconds: seconds, minutes_text: minutes_text(seconds), needed_minutes: today_goal_minutes, goal_met: seconds >= presenter.today.goal_minutes * 60,
              quick_met: presenter.today.quick_met, today: true, counted: true)
    end

    def future_day(date)
      needed = needed_minutes
      Day.new(date: date, state: :future, seconds: 0, minutes_text: (minutes_text(needed * 60) if needed), needed_minutes: needed, goal_met: false, quick_met: false,
              today: false, counted: true)
    end

    def blank_day(date, state, counted: true)
      Day.new(date: date, state: state, seconds: 0, minutes_text: nil, needed_minutes: nil, goal_met: false, quick_met: false, today: false, counted: counted)
    end

    # "1h 15m", "1h", "31m", "0m": whole minutes, rounded down.
    def minutes_text(seconds)
      hours, rest = seconds.divmod(3600)
      minutes = rest / 60
      if hours.zero? then "#{minutes}m"
      elsif minutes.zero? then "#{hours}h"
      else "#{hours}h #{minutes}m"
      end
    end

    # The range every read covers: from the earliest day the strip or the first week shows, to today (nothing past it is worked yet).
    def read_range = [ week_start, today - STRIP_BACK ].min..today

    # { date => seconds } for the range, from the ledger (Hours::Totals' rules: counted days only, never below zero, zero days absent).
    def seconds_by_date = ledger.fetch(:seconds)

    # { date => { goal:, quick: } } for the settled days of the range.
    def results = ledger.fetch(:results)

    # Both reads for the range in ONE query (the page's query budget is tight, dashboard_v2_test): the ledger's seconds, summed for each day, and the settled rows
    # (daily_results), joined on the day. The ledger's own scope (Hours::Totals.counted_for) is what is summed, so what counts as worked time stays one rule.
    def ledger
      @ledger ||= begin
        hours = Hours::Totals.counted_for(user, read_range).group(:local_date).select("hour_entries.local_date AS local_date", "SUM(hour_entries.seconds) AS seconds")
        settled = DailyResult.where(user_id: user.id, local_date: read_range).select(:local_date, :personal_goal_minutes, :quick_met)
        rows = ApplicationRecord.connection.select_all(<<~SQL.squish).cast_values
          SELECT COALESCE(hours.local_date, settled.local_date) AS local_date, hours.seconds, settled.local_date IS NOT NULL AS is_settled, settled.personal_goal_minutes, settled.quick_met
          FROM (#{hours.to_sql}) AS hours FULL OUTER JOIN (#{settled.to_sql}) AS settled ON settled.local_date = hours.local_date
        SQL
        seconds = rows.to_h { |date, total, *| [ date, [ total.to_i, 0 ].max ] }.select { |_date, total| total.positive? }
        results = rows.select { |_date, _total, is_settled, *| is_settled }.to_h { |date, _total, _settled, goal, quick| [ date, { goal: goal, quick: quick } ] }
        { seconds: seconds, results: results }
      end
    end
  end
end
