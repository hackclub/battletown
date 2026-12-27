module Nps
  # The asks of the staged survey timing (flag `nps_stages`, docs/nps-timing-plan-2026-12-15.md): a row in nps_asks opens when a player reaches a stage,
  # and each stage is asked once per player. This is the one place that opens and closes them. Nothing here is on a page's path: asks open where the
  # facts change, so no page pays for an hours query.
  #
  #   played   2 hours of counted coding time (nps.played_seconds) on at least 2 different local dates (nps.played_dates)   opens in Hours::Credit
  #   stuck    5 hours (nps.stuck_seconds) with no ship submitted                                                          opens in Hours::Credit,
  #                                                                                                                         closes as moot in Ships::Submit
  #   closing  the last nps.closing_days days of the program, for anyone who has a "played" ask                              opened and expired by `nps:open_closing`
  #
  # Asks are opened whether or not the flag is on; only showing them is flagged (NpsCadence), and so is closing them on an answer or a dismissal
  # (Nps::Submit, Nps::Dismiss, Nps::Feedback), which keeps the original timing exactly as it was while the flag is off. Only participants
  # (Nps::Eligibility) get asks. A failure while opening or closing one never reaches the caller that is doing something more important (crediting
  # hours, submitting a ship): the safe entry points report it through Rails.error and carry on.
  module Asks
    HOURS_STAGES = %w[played stuck].freeze
    # Earliest date the totals are read from; the counted-dates cutoff (Hours::Totals) is what really decides.
    EARLIEST_DATE = Date.new(2000, 1, 1)

    # What the totals say about a person, for the thresholds and for the numbers stored with an answer.
    Progress = Data.define(:seconds, :dates)

    module_function

    def staged?(user) = Features.enabled?(:nps_stages, user)

    # The person's oldest open ask: the one the staged cadence is about. One indexed query. A "closing" ask after the program has ended is never
    # returned (it is expired by the daily job, but the page must not show it in between).
    def oldest_open(user, now: Time.current)
      scope = NpsAsk.open_now.where(user_id: user.id)
      ends_on = Onboarding::DailyTime.ends_on
      scope = scope.where.not(stage: "closing") if ends_on && now.in_time_zone.to_date > ends_on
      scope.oldest_first.first
    end

    # Opens the person's ask for a stage unless there is one (open or closed: each stage is asked once). Returns the new ask, or nil.
    def open!(user, stage, now: Time.current)
      return unless Eligibility.participant?(user)

      ask = NpsAsk.create_or_find_by!(user_id: user.id, stage: stage) { |row| row.opened_at = now }
      ask if ask.previously_new_record?
    end

    # Ends an ask that is still open. A no-op (nil) when it was closed already, so two tabs or a retry never close one twice.
    def close!(ask, outcome, now: Time.current)
      return unless ask

      changed = NpsAsk.where(id: ask.id, closed_at: nil).update_all(closed_at: now, outcome: outcome, updated_at: now)
      ask.assign_attributes(closed_at: now, outcome: outcome) if changed.positive?
      ask if changed.positive?
    end

    # Counted coding time and the dates it was on (dates with time, after the same cutoff as every other total: Hours::Totals).
    def progress(user)
      by_date = Hours::Totals.seconds_by_date(user, EARLIEST_DATE..)
      Progress.new(seconds: by_date.values.sum, dates: by_date.size)
    end

    def shipped?(user) = Ship.where(user_id: user.id).where.not(submitted_at: nil).exists?

    # After Hours::Credit wrote a row: open "played" and "stuck" when their thresholds are met. The cheap row check comes before the totals query, so
    # someone who has both rows (or is not a participant) costs one probe.
    def after_credit(user, now: Time.current, config: Config.current)
      return unless Eligibility.participant?(user)

      wanted = HOURS_STAGES - NpsAsk.where(user_id: user.id, stage: HOURS_STAGES).pluck(:stage)
      # Someone who has shipped never gets "stuck", so they must not cost the totals query on every credit.
      wanted -= [ "stuck" ] if wanted.include?("stuck") && shipped?(user)
      return if wanted.empty?

      totals = progress(user)
      open!(user, "played", now: now) if wanted.include?("played") && totals.seconds >= config.played_seconds && totals.dates >= config.played_dates
      open!(user, "stuck", now: now) if wanted.include?("stuck") && totals.seconds >= config.stuck_seconds
    end

    # The same, for a caller that must never fail because of it (Hours::Credit). A savepoint, so a database error here cannot poison the caller's transaction.
    def after_credit_safely(user, now: Time.current)
      NpsAsk.transaction(requires_new: true) { after_credit(user, now: now) }
    rescue StandardError => error
      report(error, "nps.asks.after_credit")
    end

    # The person submitted a ship: a "stuck" ask that is open (waiting or due) is over, closed without being asked.
    def moot_stuck_safely(user, now: Time.current)
      NpsAsk.transaction(requires_new: true) do
        NpsAsk.open_now.where(user_id: user.id, stage: "stuck").find_each { |ask| close!(ask, "moot", now: now) }
      end
    rescue StandardError => error
      report(error, "nps.asks.moot_stuck")
    end

    # The daily job: opens "closing" for everyone with a "played" ask while the last `closing_days` days of the program are running, and expires the
    # "closing" asks still open once the program is over. Safe to repeat. Returns counts.
    def run_closing(today: Date.current, now: Time.current, config: Config.current)
      ends_on = Onboarding::DailyTime.ends_on
      return { opened: 0, expired: 0 } unless ends_on

      return { opened: 0, expired: expire_closing(now) } if today > ends_on

      opened = 0
      if today >= ends_on - (config.closing_days - 1)
        NpsAsk.where(stage: "played").includes(:user).find_each do |played|
          opened += 1 if open!(played.user, "closing", now: now)
        end
      end
      { opened: opened, expired: 0 }
    end

    def expire_closing(now)
      NpsAsk.open_now.where(stage: "closing").update_all(closed_at: now, outcome: "expired", updated_at: now)
    end
    private_class_method :expire_closing

    # What is stored with a new answer, flag on or off: counted coding seconds, ships submitted, days since onboarding.
    def snapshot(user, now: Time.current)
      onboarded = user.onboarded_at && (Hours::Days.local_date(now, user) - Hours::Days.local_date(user.onboarded_at, user)).to_i
      { counted_seconds: progress(user).seconds, ships_submitted: Ship.where(user_id: user.id).where.not(submitted_at: nil).count, days_since_onboarding: onboarded }
    end

    def report(error, step)
      Rails.error.report(error, handled: true, severity: :error, context: { step: step })
      nil
    end
    private_class_method :report
  end
end
