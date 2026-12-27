module Hours
  # Read API over the ledger, for the dashboard, streaks and coins. All values are integer seconds and are the net
  # of every row (credits and adjustments), floored at zero. Dates are the frozen local dates on the rows, so ranges are
  # plain date ranges (Date..Date inclusive, Date...Date exclusive, endless and beginless work too). A row keeps only the person's own date, never
  # the time of day, so nothing here can be re-cut into another zone's days (the Eastern days of the staff numbers, AdminClock, label these dates).
  #
  # Only COUNTED dates are read: a user's entries dated before `Hours::Days.first_counted_date(user)` (the local date
  # they signed up on, by default) stay in the ledger but are left out of every total here. Also left out: Hackatime time from
  # projects the player has not linked to a Battletown project (HourEntry.counted_toward_play). Manual credits and adjustments stay.
  module Totals
    module_function

    # { Date => seconds } for one user; dates without a row are absent. `simulated: false` leaves out a staff member's simulated time
    # (HourEntry.staff_simulation): for what other people see or are paid from (a teammate's bonus, Plinko).
    def seconds_by_date(user, range, simulated: true)
      counted_for(user, range, simulated: simulated).group(:local_date).sum(:seconds)
                                                    .transform_values { |seconds| [ seconds, 0 ].max }.select { |_, seconds| seconds.positive? }
    end

    # Seconds one user has on one local date (0 when none).
    def seconds_for_date(user, date) = [ counted_for(user, date).sum(:seconds), 0 ].max

    # Seconds across ALL users in a date range. Aggregate only: no user is identifiable from it. No production code calls this
    # (the boss reads shipped hours, Bosses::Damage); the tests keep it to check the all-users SQL cutoff (`counted`) against
    # the per-user Ruby one.
    def seconds_in_range(range) = [ counted.where(local_date: range).sum(:seconds), 0 ].max

    # How many users have at least `active_seconds` (default 15 minutes, config/game.yml) on that local date. NOT the daily active people of /admin
    # (AdminMetrics: 15 minutes of Hackatime time on a project linked to a live Battletown project; this counts every project and source). No production code calls
    # this any more (the boss stage counts a rolling last 24 hours, Bosses::Fighters); the tests keep it to check the all-users SQL
    # cutoff (`counted`) against the per-user Ruby one, like seconds_in_range.
    def active_user_count(date, minimum: Config.current.active_seconds)
      per_user = counted.where(local_date: date).group("hour_entries.user_id")
                        .having("SUM(hour_entries.seconds) >= ?", minimum).select("hour_entries.user_id")
      HourEntry.from(per_user, :active_users).count
    end

    # { Date => seconds } for one user straight from the ledger, counted or not. For the development ledger page only:
    # the game reads seconds_by_date.
    def ledger_seconds_by_date(user, range)
      HourEntry.where(user_id: user.id, local_date: range).group(:local_date).sum(:seconds)
    end

    # One user's entries on counted dates inside `range` (a Date or a range). `simulated: false` as in seconds_by_date.
    def counted_for(user, range, simulated: true)
      scope = HourEntry.counted_toward_play.where(user_id: user.id, local_date: range).where(local_date: Days.first_counted_date(user)..)
      simulated ? scope : scope.without_staff_simulation
    end

    # Every user's entries on counted dates: the same rule as Days.first_counted_date, worked out in SQL from the
    # frozen `users.signed_up_on`.
    def counted(config: Config.current)
      HourEntry.counted_toward_play.joins(:user)
               .where("hour_entries.local_date >= users.signed_up_on - CAST(? AS integer)", config.days_before_signup_counted)
    end
  end
end
