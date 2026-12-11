module Dashboard
  # "How long do I need to code each day to get my prize?", for the chosen prize: the coins still missing, turned into coding time at what
  # an approved hour is worth right now (the base rate plus the streak bonus, or the welcome-back floor, that applies today), judged by
  # Pace::Needed (the one rule onboarding shares). Nil when no prize is chosen or the prize is free.
  #
  #   * Progress is the coins already in the balance plus the time coded on the active project since its last ship (it turns into coins
  #     when the ship is approved), valued at today's rate. So the bonus shortens the time left, never the price. The rate is held at
  #     today's bonus: it does not assume the streak keeps climbing.
  #   * `seconds_to_go` is what is missing now, up to the next whole minute (never promised sooner than it can happen).
  #   * The need is worked out from the start of the day: `seconds_to_go` PLUS today's coded seconds that are in the unshipped window (clamped to the price), so it
  #     does not shrink while someone codes. Today's time on another project, or already on a ship (its coins only land when it is approved), was never taken off
  #     `seconds_to_go`, so it is not added back (it would count twice). Without that, 55 minutes coded against a need of 60 could drop the need to 45 and read as met at once.
  #   * `needed.minutes` is the pace the player chose when it gets the prize by the end of the program, else the lowest on the grid that
  #     does (Pace::Needed); `eta_date` is the day the prize lands at that pace, every day counting, today as day one (see Pace::Needed).
  #
  # It is an estimate (it applies the gradient to all unshipped time, ignoring the cutoff before which hours never deflate): the real payout bonus is
  # paid per settled day, eases off after the first hours on one ship, and crew or quest bonuses are not counted. Nothing here is stored.
  class PrizePlan
    # `lines` has one Line for each of `options`. `start_coins` is the balance the plan starts from at the start of today (whole coins, rounded
    # down), `days_to_end` the days from today to the program's last day (nil when there is no length to draw).
    Chart = Data.define(:start_coins, :price_coins, :days_to_end, :lines)

    # `slope_per_day` is the coins a day at that pace, exact (a Rational): round it before it is shown. `stop_day` counts days from today (day
    # one is 0), the day the line reaches the price.
    Line = Data.define(:minutes, :slope_per_day, :stop_day, :eta_date, :reaches)

    def self.for(presenter)
      prize = presenter.prize
      new(presenter, prize) unless prize.nil? || prize.free
    end

    # The coins the time coded since the last ship turns into once approved at today's bonus (Dashboard::ShipEstimate, which the ship pop-up shows too).
    def self.coded_unshipped_coins(presenter) = Dashboard::ShipEstimate.coins(presenter)

    attr_reader :needed, :seconds_to_go, :plan_seconds, :to_go_coins, :price_coins

    delegate :eta_date, to: :needed

    def initialize(presenter, prize)
      @presenter = presenter
      @price_coins = prize.price_coins
      progress_coins = prize.balance + self.class.coded_unshipped_coins(presenter)
      @to_go_coins = [ prize.price_coins - progress_coins, 0 ].max
      @seconds_to_go = seconds_for(@to_go_coins)
      @plan_seconds = @to_go_coins.zero? ? 0 : [ @seconds_to_go + window_today_seconds, seconds_for(prize.price_coins) ].min
      @needed = Pace::Needed.call(seconds_left: @plan_seconds, chosen_minutes: user.pace, today: today, ends_on: ends_on)
    end

    def reached? = needed.state == :reached

    # The whole hours still to go, rounded up ("about 18 hours of coding to go").
    def hours_to_go = (seconds_to_go / 3600r).ceil

    # Does `minutes` a day get the prize by the end of the program, and on what day does it land?
    def reaches?(minutes) = Pace::Needed.reaches?(plan_seconds, minutes, needed.days_left)

    def eta(minutes) = Pace::Needed.eta(plan_seconds, minutes, from: today)

    # The paces (User::PACES) that get the prize by the end of the program: what Change goal and Settings offer. All of them when nothing is left to earn.
    def paces = @paces ||= Pace::Needed.reaching(seconds_left: plan_seconds, today: today, ends_on: ends_on)

    # The rows to show (Pace::Needed::Option), slowest first. Empty when nothing is left to earn.
    def options
      @options ||= Pace::Needed.options(seconds_left: plan_seconds, chosen_minutes: user.pace, today: today, ends_on: ends_on)
    end

    # The few options the calendar shows (Pace::Needed::Option, slowest first): the player's own pace, the lowest pace that gets the prize, and one pace just too slow
    # to make it (the player's own when that is the one that does not make it; with nothing that makes it, the biggest pace there is). Empty when nothing is left to earn.
    def cards
      @cards ||= begin
        chosen = options.find(&:chosen)
        lowest = options.select(&:reaches).min_by(&:minutes)
        too_slow = options.reject(&:reaches).select { |option| lowest.nil? || option.minutes < lowest.minutes }.max_by(&:minutes)
        too_slow = nil if chosen && !chosen.reaches && lowest
        [ chosen, lowest, too_slow ].compact.uniq(&:minutes).sort_by(&:minutes)
      end
    end

    # The coins-to-prize picture: a start, the price, the days to the end and a line for each option. Nil when there is nothing left to
    # earn or no program length to draw it against.
    def chart
      return if reached? || needed.days_left.nil? || !needed.days_left.positive?

      @chart ||= Chart.new(start_coins: [ price_coins - plan_seconds * rate_milli / 3_600_000r, 0 ].max.floor, price_coins: price_coins,
                           days_to_end: needed.days_left - 1, lines: options.map { |option| line_for(option) })
    end

    private

    def user = @presenter.user

    # Today's coded time that is in the active project's unshipped window: the part of `seconds_to_go` that coding today took off.
    def window_today_seconds = @presenter.project&.window_today_seconds.to_i

    def today = @presenter.today_date

    def ends_on = Onboarding::DailyTime.ends_on

    def bonus_bps = @presenter.active_bonus_bps

    # Coins per coded, approved hour times 1000 (an integer, so nothing here is a float).
    def rate_milli = Game::Config.current.coins_per_hour * (10_000 + bonus_bps) / 10

    # The time those coins take at today's rate, up to the next whole minute.
    def seconds_for(coins) = (coins * 3600 * 1000 / rate_milli.to_r / 60).ceil * 60

    def line_for(option)
      Line.new(minutes: option.minutes, slope_per_day: Rational(option.minutes * rate_milli, 60 * 1000), stop_day: (option.eta_date - today).to_i,
               eta_date: option.eta_date, reaches: option.reaches)
    end
  end
end
