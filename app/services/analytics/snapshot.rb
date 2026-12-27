module Analytics
  # Stores today's aggregates in analytics_daily_snapshots (one row per key per day, upserted, so the hourly job keeps today current and a finished
  # day keeps the last value it had). Numbers only: no user id, no name, nothing that points at a person. Staff, simulated and listed test players
  # are left out (User.analytics_included). The history is the point: deleting a person or changing a ship's status rewrites anything recomputed
  # from the live tables, but a stored row does not move. Nothing is ever deleted from the table.
  #
  # The numbers are stored exactly, small cells included: the table is read only by operators, and a "<5" written here could never be turned back
  # into the number. Anything that shows them to a reader applies the small-cell rule when it displays them (Analytics::Report.suppress).
  #
  # DAYS are Eastern Time (AdminClock, `admin.dau_time_zone`): a day's flows are counted from its Eastern midnight up to the next one (23 hours on the
  # spring daylight saving day, 25 on the autumn one). The hourly run is at :45 UTC and Eastern midnight is 04:00 or 05:00 UTC, so the last run of a
  # day still stops 15 minutes short of midnight. The first run after midnight therefore finishes the day before (finalize_previous_day): it
  # rewrites that day's flows for the whole day and leaves its gauges as the last run stored them.
  #
  # Before this change the days were UTC, and those rows stay as they were (a stored row never moves). A row written on an Eastern day carries
  # snapshot.admin_zone = 1; a day without it is a UTC day. The CUTOVER: the first Eastern day after a stored UTC day starts where that UTC day
  # ended (UTC midnight, 4 or 5 hours before Eastern midnight) instead of at its own Eastern midnight, so those hours are counted once, on the
  # Eastern day, and never fall between the two (a 28 or 29 hour day; snapshot.window_minutes says how long each day's window was). A UTC day that
  # was already finished is never rewritten as an Eastern one (that would count the hours it already holds twice).
  #
  # Keys (a dot-separated lowercase path, at most 60 characters):
  #   funnel.<step>.ever      people who ever reached the step (AdminMetrics::FUNNEL_STEPS; each step on its own)
  #   people.total, people.active, people.visited, people.active_either, people.site_day, signups, hours.coded_seconds
  #                           people.active is the HEADLINE daily active people of /admin (AdminMetrics): 15 minutes of Hackatime time on a project linked
  #                           to a live Battletown project (before this definition it was the either-way rule, so the stored history steps down once);
  #                           people.visited is the people who used the platform that day (a day of presence, onboarded only);
  #                           people.active_either is the older rule: visited OR any real coding (a minute) on a linked project;
  #                           people.site_day is every person with a day of presence (no onboarding test); hours.coded_seconds is linked projects only
  #   ships.<status>, ships.pending_review, ships.oldest_wait_hours, orders.<status>
  #   coins.issued.<kind>, coins.spent.<kind>               coins over the day
  #   boss.damage_seconds                                   RAW shipped seconds on the boss(es) live today (two on the day one fell and the next
  #                                                         one spawned), before any multiplier
  #   boss.damage_hp                                        the same ships as the bosses count them: HP dealt, each ship times its own multiplier
  #   visits.total, visits.signed_up                        sessions that began today, and those whose person signed up in them
  #   notifications.<channel>.<kind>.<status>               rows due today
  #   hackatime.healthy, .needs_reconnect, .never_synced
  #   events.total, events.<name>                           events today
  #   snapshot.final                                        1 once the day's flows were finished after midnight (a day without it is still open)
  #   snapshot.admin_zone                                   1: an Eastern day (AdminClock); a day without it is a UTC day from before the change
  #   snapshot.window_minutes                               how long the day's flow window was: 1440, 1380 or 1500 on a daylight saving day,
  #                                                         longer once on the cutover day
  # Gauges (funnel, ships, orders, hackatime, boss, people.total) describe the moment the job ran, so only a run for today writes them; flows
  # (people.active, people.visited, people.active_either, hours, signups, coins, visits, events, notifications) cover the Eastern day. The three
  # people figures and hours.coded_seconds are AdminMetrics' row for the date, whose days are each person's own date (AdminMetrics explains why).
  class Snapshot
    FINAL_KEY = "snapshot.final".freeze
    ZONE_KEY = "snapshot.admin_zone".freeze
    WINDOW_KEY = "snapshot.window_minutes".freeze
    Result = Data.define(:day, :keys)

    # Finishes yesterday's flows once (the day's last hourly run stops at :45). Only a day the job already ran for; nil when there is nothing to do.
    def self.finalize_previous_day(today: AdminClock.today)
      day = today - 1
      stored = AnalyticsDailySnapshot.where(day: day)
      return if !stored.exists? || stored.exists?(key: FINAL_KEY)

      call(day: day)
    end

    def self.call(day: AdminClock.today) = new(day).call

    # Whether `day` was stored as a UTC day (before the change): it has rows, none of them the zone marker.
    def self.utc_day?(day)
      stored = AnalyticsDailySnapshot.where(day: day)
      stored.exists? && !stored.exists?(key: ZONE_KEY)
    end

    def initialize(day)
      @day = day
      eastern = AdminClock.window(day)
      # The cutover: right after a stored UTC day, start where it ended (see the top of the class).
      starts = self.class.utc_day?(day - 1) ? day.in_time_zone("UTC") : eastern.begin
      @window = starts...eastern.end
      @open = day >= AdminClock.today
      @rows = {}
    end

    def call
      # A finished UTC day keeps what it has (rewriting it as an Eastern day would count its hours twice); nothing is written.
      return Result.new(day: @day, keys: 0) if self.class.utc_day?(@day) && AnalyticsDailySnapshot.exists?(day: @day, key: FINAL_KEY)

      total(ZONE_KEY, 1)
      total(WINDOW_KEY, ((@window.end - @window.begin) / 60).round)
      metrics = AdminMetrics.new(today: @day, minimum_seconds: Game::Config.current.quick_seconds)
      people(metrics)
      coins
      visits
      notifications
      events
      if @open
        funnel(metrics)
        ships
        orders
        boss
        hackatime
      else
        total(FINAL_KEY, 1)
      end
      write
    end

    private

    def users = User.analytics_included

    def measured = users.select(:id)

    def total(key, value) = @rows[key] = value.to_i

    def funnel(metrics)
      AdminMetrics::FUNNEL_STEPS.keys.zip(metrics.funnel).each { |step, row| total("funnel.#{step}.ever", row.count) }
    end

    def people(metrics)
      today = metrics.daily.last
      total("people.total", users.count) if @open
      total("people.active", today.active_users)
      total("people.visited", today.visited)
      total("people.active_either", today.active_either)
      total("hours.coded_seconds", today.seconds)
      total("people.site_day", AnalyticsSiteDay.where(day: @day).count)
      total("signups", users.where(created_at: @window).count)
    end

    def ships
      mine = Ship.where(user_id: measured)
      status_cells("ships", mine, Ship::STATUSES)
      waiting = mine.where(status: "submitted")
      total("ships.pending_review", waiting.count)
      oldest = waiting.minimum(:submitted_at)
      total("ships.oldest_wait_hours", oldest ? ((Time.current - oldest) / 1.hour).floor : 0)
    end

    def orders = status_cells("orders", Order.where(user_id: measured), Order::STATUSES)

    # One key per status (a status nobody has is a 0): the number of rows.
    def status_cells(prefix, scope, statuses)
      found = scope.group(:status).count
      statuses.each { |status| total("#{prefix}.#{status}", found.fetch(status, 0)) }
    end

    def coins
      rows = CoinTransaction.where(user_id: measured, created_at: @window).group(:kind, Arel.sql("amount > 0")).pluck(:kind, Arel.sql("amount > 0"), Arel.sql("SUM(ABS(amount))"))
      rows.each { |kind, credit, sum| total("coins.#{credit ? 'issued' : 'spent'}.#{kind}", sum) }
    end

    # The damage dealt to the bosses live on this (Eastern) day, summed: one boss on an ordinary day, and on the day a boss fell and its successor
    # spawned both of them (the fallen boss's final total and the new boss's so far), so the day's number never drops the first. A boss is live
    # on the day when it spawned before the day ended and had not ended before it began (spawned_at and ended_at; a boss with no end is live).
    # `damage_seconds` stays the raw shipped seconds (what it always was, so the history lines up); `damage_hp` is the same ships times the
    # multiplier each was stamped with, floored to a whole HP, which is what the boss's health bar counts.
    def boss
      bosses = Boss.where("#{Boss::WINDOW_START_SQL} < ? AND #{Boss::WINDOW_END_SQL} > ?", @window.end, @window.begin).to_a
      return if bosses.empty?

      ships = Ship.where(boss_id: bosses.map(&:id), status: Ship::WINDOW_STATUSES, user_id: measured)
      total("boss.damage_seconds", Bosses::BossMath.damage(ships.sum(Arel.sql(Bosses::Damage::SECONDS)).to_i))
      # Floored per boss, then added, so the day's number is the sum of the HP the bars showed (floor of a sum could be an HP more).
      total("boss.damage_hp", ships.group(:boss_id).sum(Arel.sql(Bosses::Damage::WEIGHTED)).values.sum { |weighted| Bosses::BossMath.to_hp(weighted.to_i / 1000) })
    end

    def visits
      today = AnalyticsVisit.where(started_at: @window)
      total("visits.total", today.count)
      total("visits.signed_up", today.joins(:user).where("users.created_at >= analytics_visits.started_at").count)
    end

    def notifications
      Notification.where(user_id: measured, due_at: @window).group(:channel, :kind, :status).count
                  .each { |(channel, kind, status), count| total("notifications.#{channel}.#{kind}.#{status}", count) }
    end

    def hackatime
      connections = HackatimeConnection.where(user_id: measured)
      people = connections.count
      broken = connections.where(needs_reconnect: true).count
      unsynced = connections.where(needs_reconnect: false, last_synced_at: nil).count
      total("hackatime.needs_reconnect", broken)
      total("hackatime.never_synced", unsynced)
      total("hackatime.healthy", people - broken - unsynced)
    end

    def events
      today = AnalyticsEvent.where(occurred_at: @window)
      total("events.total", today.count)
      today.group(:name).count.each { |name, count| total("events.#{name}", count) }
    end

    # One upsert for the day: a rerun overwrites today's numbers and never touches another day's.
    def write
      AnalyticsDailySnapshot.upsert_all(@rows.map { |key, value| { day: @day, key: key, value: value } }, unique_by: %i[day key])
      Result.new(day: @day, keys: @rows.size)
    end
  end
end
