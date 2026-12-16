module Dashboard
  # "Am I on track for my prize?": the coins still missing, turned into coding time at what an approved hour is worth to this
  # person right now (the base rate plus the streak bonus, or the welcome-back floor, that applies today), and judged against
  # the pace the prize needs (Dashboard::PrizePlan, from Pace::Needed: the pace they chose when it gets the prize by the end of the
  # program, else the lowest that does), the way Save Point judges a daily pace.
  #
  #   * Progress is the coins already in the balance plus the time coded on the active project since its last ship (it turns
  #     into coins when the ship is approved), valued at today's rate. So the bonus shortens the time left, never the price.
  #   * "To go" is held at today's bonus: it does not assume the streak keeps climbing.
  #   * Status: :reached (enough coins, or enough coded time that shipping will do it), :starting (their first counted day,
  #     no verdict yet), :on_track (the last days, up to a week, add up to at least the needed time for those days) or :behind.
  #   * The finish date is where the needed pace would land (a plan, not a promise); the date at their own pace shows only when
  #     that pace gets the prize by the end of the program.
  #
  # It is an estimate (it applies the gradient to all unshipped time, ignoring the cutoff before which hours never deflate): the real payout bonus is paid per settled day, eases off after the first hours on one ship, and crew or quest
  # bonuses are not counted. Nothing here is stored. Nil when no prize is chosen or the prize is free.
  class PrizePace
    Status = Data.define(:state, :badge, :to_go, :bonus, :plan, :bonus_percent, :date_text, :late_text)

    WEEK = 7

    def self.for(presenter) = new(presenter).status

    def initialize(presenter)
      @presenter = presenter
    end

    def status
      plan = @presenter.prize_plan
      return unless plan

      state = state_for(plan)
      Status.new(state: state, badge: BADGES.fetch(state), to_go: to_go_text(state, plan), bonus: bonus_text,
                 plan: plan_text(state, plan), bonus_percent: bonus_bps,
                 date_text: (finish_date_text(plan) unless state == :reached), late_text: (late_text(plan) unless state == :reached))
    end

    BADGES = { reached: "Enough for it", starting: nil, on_track: "On track", behind: "Behind" }.freeze # no badge for someone just starting

    private

    def user = @presenter.user

    def today = @presenter.today_date

    def bonus_bps = @presenter.active_bonus_bps

    def state_for(plan)
      return :reached if plan.reached?
      return :starting if days_counted < 2

      recent_minutes >= plan.needed.minutes * days_counted ? :on_track : :behind
    end

    # Reached: the coins are in the balance, or approved and waiting for the boss (Coins::Hold), or still to be shipped.
    def reached_text(plan)
      return "You have the coins. Spend them in the armoury." if @presenter.coins.total >= plan.price_coins
      return "Your coins arrive when the boss is defeated." if @presenter.held.any? && @presenter.coins.total + @presenter.held.total >= plan.price_coins

      "Ship your time and you have the coins."
    end

    def to_go_text(state, plan)
      return (reached_text(plan)) if state == :reached

      "About #{Dashboard::Duration.human(plan.seconds_to_go)} of coding to go"
    end

    def bonus_text
      return if bonus_bps.zero?

      "with your #{Dashboard::Presenter.percent_text(bonus_bps)} bonus"
    end

    def plan_text(state, plan)
      return if state == :reached

      "At #{plan.needed.minutes} minutes a day, around #{plan.eta_date.strftime('%-d %b')}"
    end

    # The prize date at the player's own pace, worked out by the rule the quiz used for the plan the player signed (Onboarding::Story.date_text of
    # Pace::Needed.eta), on the time still to earn. Nil when that pace is too slow to get there by the program's end: late_text says so instead.
    def finish_date_text(plan)
      return unless plan.needed.chosen_reaches

      Onboarding::Story.date_text(plan.eta(user.pace))
    end

    # "This pace won't make it by December 31. 1 hour a day would." (the lowest pace that would, from the grid)
    def late_text(plan)
      return if plan.needed.chosen_reaches

      ends = Onboarding::DailyTime.ends_on
      by = ends ? " by #{Onboarding::Story.date_text(ends)}" : " before the program ends"
      faster = plan.needed.minutes if plan.needed.state == :raised
      "#{Dashboard::Presenter.minutes_text(user.pace)} a day won't make it#{by}.#{" #{Onboarding::DailyTime.text(faster).sub('about ', '').capitalize} would." if faster}"
    end

    # The needed time over the days that count so far, up to a week, so a new person is not "behind" on day two.
    def days_counted = [ [ (today - Hours::Days.first_counted_date(user)).to_i + 1, 1 ].max, WEEK ].min

    def recent_minutes
      range = (today - (days_counted - 1))..today
      Game::HoursSource.current.seconds_by_date(user, range).values.sum / 60.0
    end
  end
end
