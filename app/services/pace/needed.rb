module Pace
  # The one rule for "how long do I need to code each day to get my prize by the end of the program?". The sums are pure (numbers in,
  # numbers out: no presenter, no database); the entry points (`call`, `options`, `reaching`, `program_days`) take `today:` and `ends_on:` and default them to the real day and
  # the configured end (Onboarding::DailyTime.ends_on), so a caller or a test can pass its own. Onboarding (a new player, the full price) and the dashboard (coins still
  # missing) read the very same sum.
  #
  #   * `seconds_left` is the coding time still to earn, in seconds at whatever rate the caller values it (onboarding: the price as
  #     plain hours; the dashboard: the coins still missing at today's bonus).
  #   * `days_left` counts today through the program's last day, inclusive, and every day of the week (Onboarding::DailyTime.card_days: the
  #     real days left, else the stand-in length while no end date is set; zero or less once the program is over; nil only when there is no
  #     length at all, and then every pace reaches).
  #   * A pace reaches the prize when ceil(seconds_left / 60 / minutes) <= days_left.
  #
  # The needed pace: the one the player chose (users.pace_minutes) when it reaches; otherwise the lowest value on the grid that does;
  # when nothing on the grid does, the biggest value, flagged :out_of_reach. States:
  #
  #   :reached       nothing is left to earn (minutes is nil)
  #   :on_chosen     the chosen pace reaches
  #   :raised        it does not, so `minutes` is the lowest grid pace that does
  #   :out_of_reach  nothing on the grid does (or the program is over): `minutes` is the biggest grid pace
  #
  # ETA semantics. `eta_date` is the day the last needed minute is coded at `minutes` a day, every day, counting `from` (today) as day
  # one, so a prize that needs exactly `days_left` days lands on `ends_on` itself, and one that needs a day more lands after it. With
  # `today_done: true` day one is tomorrow instead, for a caller that has already taken today's coding out of `seconds_left`. The
  # dashboard instead keeps today's coding IN `seconds_left` (so the figure does not shrink while someone codes) and leaves it false.
  # Nothing here invents an end date: with none set the stand-in length stands in for the days, and with `days_left` nil there is
  # no limit at all.
  module Needed
    # The paces a daily need can be, in minutes. Every value is also a saveable users.pace_minutes (User::PACES).
    GRID = User::PACES

    Result = Data.define(:state, :minutes, :chosen_minutes, :chosen_reaches, :days_left, :seconds_left, :eta_date, :ends_on)

    # One row of the pace choices: `reaches` gets the prize by the end of the program, `chosen` is the player's own pace, `effective` is
    # the one the rule uses (Result#minutes).
    Option = Data.define(:minutes, :eta_date, :reaches, :chosen, :effective)

    module_function

    # The days the program counts against, from today (see above). `days_left:` overrides for a caller with its own window (onboarding's
    # "in a month").
    def program_days(today: Time.zone.today, ends_on: Onboarding::DailyTime.ends_on)
      Onboarding::DailyTime.card_days(today: today, ends_on: ends_on)
    end

    def call(seconds_left:, chosen_minutes: nil, today: Time.zone.today, ends_on: Onboarding::DailyTime.ends_on, grid: GRID,
             days_left: program_days(today: today, ends_on: ends_on))
      seconds = [ seconds_left.to_r, 0r ].max
      if seconds.zero?
        return Result.new(state: :reached, minutes: nil, chosen_minutes: chosen_minutes, chosen_reaches: true, days_left: days_left, seconds_left: seconds,
                          eta_date: nil, ends_on: ends_on)
      end

      chosen_reaches = reaches?(seconds, chosen_minutes, days_left)
      state, minutes = if chosen_reaches
        [ :on_chosen, chosen_minutes ]
      elsif (lowest = lowest(seconds, days_left, grid: grid))
        [ :raised, lowest ]
      else
        [ :out_of_reach, grid.max ]
      end
      Result.new(state: state, minutes: minutes, chosen_minutes: chosen_minutes, chosen_reaches: chosen_reaches, days_left: days_left, seconds_left: seconds,
                 eta_date: eta(seconds, minutes, from: today), ends_on: ends_on)
    end

    # Does `minutes` a day earn `seconds_left` within `days_left` days? False for no time a day (and a forged 0 never divides) and for a
    # program that is over; true with no length at all.
    def reaches?(seconds_left, minutes, days_left)
      return false unless minutes.is_a?(Numeric) && minutes.positive?
      return true if days_left.nil?
      return false unless days_left.positive?

      (seconds_left.to_r / 60 / minutes).ceil <= days_left
    end

    # The lowest grid pace that reaches in `days_left` days; nil when none does (or there are no days).
    def lowest(seconds_left, days_left, grid: GRID)
      return unless seconds_left.to_r.positive? && (days_left.nil? || days_left.positive?)

      grid.sort.find { |minutes| reaches?(seconds_left, minutes, days_left) }
    end

    # Every grid pace that reaches (the whole grid when nothing is left to earn).
    def reaching(seconds_left:, today: Time.zone.today, ends_on: Onboarding::DailyTime.ends_on, grid: GRID, days_left: program_days(today: today, ends_on: ends_on))
      return grid.sort unless seconds_left.to_r.positive?

      grid.sort.select { |minutes| reaches?(seconds_left, minutes, days_left) }
    end

    # The day the prize is earned at `minutes` a day (see the ETA semantics above); nil with nothing left or no time a day.
    def eta(seconds_left, minutes, from:, today_done: false)
      return unless minutes.is_a?(Numeric) && minutes.positive? && seconds_left.to_r.positive?

      days = (seconds_left.to_r / 60 / minutes).ceil
      from + (days - 1) + (today_done ? 1 : 0)
    end

    # The choices to show for the player, slowest first: every pace that reaches, the one slower pace just short of them ("won't make it by
    # 31 Dec"; the biggest when nothing reaches) and the player's own. Empty when nothing is left to earn.
    def options(seconds_left:, chosen_minutes: nil, today: Time.zone.today, ends_on: Onboarding::DailyTime.ends_on, grid: GRID,
                days_left: program_days(today: today, ends_on: ends_on))
      result = call(seconds_left: seconds_left, chosen_minutes: chosen_minutes, today: today, ends_on: ends_on, grid: grid, days_left: days_left)
      return [] if result.state == :reached

      fits = reaching(seconds_left: result.seconds_left, grid: grid, days_left: days_left)
      too_slow = fits.empty? ? grid.max : grid.select { |minutes| minutes < fits.first }.max
      (fits + [ too_slow, chosen_minutes ]).compact.uniq.sort.map do |minutes|
        Option.new(minutes: minutes, eta_date: eta(result.seconds_left, minutes, from: today), reaches: reaches?(result.seconds_left, minutes, days_left),
                   chosen: minutes == chosen_minutes, effective: minutes == result.minutes)
      end
    end
  end
end
