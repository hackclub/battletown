module Dms
  # The streak saver, ported from Save Point (62% of the players it reached built that day). Not an after-sync step: it is for the evening, so a scan
  # (`bin/rails dms:streak_saver`, every 15 minutes from cron) offers it.
  #
  # Eligible: a player with a 15-minute streak of 2 or more days (settled through yesterday) whose day has not counted yet, and whose own local clock is
  # between 18:00 and 21:00 (their time zone: a player with none set is skipped, since their evening is unknown), outside quiet hours. At most one per streak:
  # the subject is the day the streak started, so saving it and later losing it and rebuilding is a new streak and may be offered again.
  #
  # The copy is true whether or not the player has their freeze (game.yml streaks.freeze_*): it says what a session before midnight makes, and only adds the
  # reset warning when the freeze is already used.
  #
  # The offer goes through Dms::Engine.offer, so the message's switch, the audience and the global caps all apply. Its goal (the day counts) is marked by
  # Dms::Conversions. The scan does nothing at all while the message is off.
  module StreakSaver
    KEY = "streak_saver".freeze
    FROM_HOUR = 18
    UNTIL_HOUR = 21
    MIN_STREAK = 2

    Result = Data.define(:scanned, :offered)

    module_function

    def scan(now: Time.current)
      return Result.new(scanned: 0, offered: 0) unless DmMessage.exists?(key: KEY, enabled: true)

      scanned = 0
      offered = 0
      candidates(now).find_each do |user|
        scanned += 1
        offered += 1 if call(user, now: now)
      rescue StandardError => error
        Rails.error.report(error, handled: true, severity: :error, context: { step: "Dms::StreakSaver" })
      end
      Rails.logger.info("dms.streak_saver scanned=#{scanned} offered=#{offered}")
      Result.new(scanned: scanned, offered: offered)
    end

    # Onboarded players with a Slack id, in a time zone where it is evening now, with a counted day in the last few days (a streak of 2 needs one).
    def candidates(now)
      zones = User.where.not(time_zone: [ nil, "" ]).distinct.pluck(:time_zone).select { |zone| in_window?(now, zone) }
      User.where.not(onboarded_at: nil).where.not(slack_id: [ nil, "" ]).where(time_zone: zones)
          .where(id: DailyResult.where(quick_met: true, local_date: (now.utc.to_date - 3)..).select(:user_id))
    end

    # The DmSend (or nil), for one player.
    def call(user, now: Time.current)
      return nil unless user&.onboarded? && user.time_zone.present? && in_window?(now, user.time_zone)
      return nil if Notifications::QuietHours.deferral(now, user.time_zone)

      today = Hours::Days.today(user.time_zone, now: now)
      subject = "#{KEY}:#{streak_start(user).iso8601}"
      _message, reason = Engine.check(user: user, key: KEY, subject_key: subject, now: now)
      return nil if reason

      snapshot = Dashboard::Streaks.call(user: user, today: today)
      return nil if snapshot.carried_quick < MIN_STREAK || snapshot.quick_today_met

      Engine.offer(user: user, key: KEY, subject_key: subject, vars: vars(snapshot, today), buttons_vars: { dashboard_url: Notifications::Links.dashboard }, now: now)
    end

    # True when the clock in `zone` reads 18:00 to 20:59.
    def in_window?(now, zone)
      Time.find_zone(zone)&.then { |tz| now.in_time_zone(tz).hour.between?(FROM_HOUR, UNTIL_HOUR - 1) } || false
    end

    # The first day of the player's current streak: the day after the latest settled day that left the streak at 0 (a missed day with no freeze), or their
    # first counted day. A frozen day keeps its streak above 0, so a freeze never starts a new streak here.
    def streak_start(user)
      reset = DailyResult.where(user_id: user.id, streak_15: 0).maximum(:local_date)
      reset ? reset + 1 : Hours::Days.first_counted_date(user)
    end

    def vars(snapshot, today)
      next_day = snapshot.carried_quick + 1
      {
        date: today.iso8601,
        streak_days: snapshot.carried_quick,
        next_day: next_day,
        next_bonus: Dashboard::Presenter.percent_text(Game::BonusRamp.bps(next_day)),
        next_bonus_text: Words.with_article(Dashboard::Presenter.percent_text(Game::BonusRamp.bps(next_day))),
        mark_minutes: Game::Config.current.quick_seconds / 60,
        mark_session: Words.with_article("#{Game::Config.current.quick_seconds / 60}-minute").capitalize,
        freeze_note: snapshot.freeze_ready ? "" : " Your freeze is used up, so a missed day would reset it."
      }
    end
  end
end
