module Dms
  # Three numbers that say whether DMs strike the balance between reminding and spamming, per Eastern day (AdminClock) for the last DAYS days, shown on
  # /admin/messages. Counts only (no names, no Slack ids). Staff, simulated players and testers are left out (Analytics::Exclusion), test sends never count.
  #
  # 1. Load: how many Slack DMs each person got a day, from the notifications outbox (the old reminders and the engine's own sends, kind "dm", both write
  #    one row) with status sent. The average over the people who got any, and how many got 3 or more (the spam signal).
  # 2. DM to ship: of the ship-ladder DMs sent that day (SHIP_KEYS), how many were followed by a ship by the same person within 24 hours, and how many were
  #    clicked, acted on and converted.
  # 3. Mutes: people who muted DMs, chose critical-only or opted out from a DM, new each day, and everyone who limited DMs by then (a person counted once).
  module Health
    DAYS = 14
    HEAVY = 3
    SHIP_KEYS = %w[ship_reminder_dm ship_last_call ship_costing].freeze
    FOLLOW_UP = "24 hours".freeze

    LoadDay = Data.define(:date, :people, :messages, :heavy) do
      def average = people.zero? ? 0.0 : (messages.to_f / people).round(2)
    end
    ShipDay = Data.define(:date, :sent, :shipped, :clicked, :acted, :converted)
    MuteDay = Data.define(:date, :muted, :critical_only, :opted_out, :limited, :limited_total)
    # totals: people now muted, on critical-only, who ever opted out from a DM, and who did any of the three.
    Result = Data.define(:today, :volume, :ship, :mutes, :totals)

    module_function

    def call(today: AdminClock.today)
      first = today - (DAYS - 1)
      window = AdminClock.midnight(first)...AdminClock.midnight(today + 1)
      Result.new(today: today, volume: load_days(first, today, window), ship: ship_days(first, today, window), mutes: mute_days(first, today, window), totals: totals)
    end

    def included_users = "SELECT users.id FROM users WHERE #{Analytics::Exclusion.included_sql}"

    # One aggregate: a row per person per day inside, a row per day outside.
    def load_days(first, today, window)
      sent_day = AdminClock.sql_date("notifications.sent_at")
      rows = Notification.where(channel: "slack_dm", status: "sent", sent_at: window).where("notifications.user_id IN (#{included_users})")
                         .group(Arel.sql(sent_day), :user_id).select(Arel.sql("#{sent_day} AS day, COUNT(*) AS n")).to_sql
      by_day = ActiveRecord::Base.connection.select_rows(
        "SELECT day, COUNT(*), SUM(n), COUNT(*) FILTER (WHERE n >= #{HEAVY}) FROM (#{rows}) per_person GROUP BY day"
      ).to_h { |day, people, messages, heavy| [ day.to_date, [ people.to_i, messages.to_i, heavy.to_i ] ] }
      (first..today).map { |date| LoadDay.new(date: date, **%i[people messages heavy].zip(by_day.fetch(date, [ 0, 0, 0 ])).to_h) }
    end

    # Ship-ladder DMs by the day they went out. A ship counts when the same person submitted one between the send and 24 hours later.
    def ship_days(first, today, window)
      sent_day = AdminClock.sql_date("dm_sends.sent_at")
      followed = "EXISTS (SELECT 1 FROM ships WHERE ships.user_id = dm_sends.user_id AND ships.submitted_at >= dm_sends.sent_at AND ships.submitted_at < dm_sends.sent_at + interval '#{FOLLOW_UP}')"
      rows = DmSend.joins(:dm_message).where(test: false, status: "sent", sent_at: window, dm_messages: { key: SHIP_KEYS }).where("dm_sends.user_id IN (#{included_users})")
                   .group(Arel.sql(sent_day))
                   .pluck(Arel.sql(sent_day), Arel.sql("COUNT(*)"), Arel.sql("COUNT(*) FILTER (WHERE #{followed})"), Arel.sql("COUNT(*) FILTER (WHERE dm_sends.clicked_at IS NOT NULL)"),
                          Arel.sql("COUNT(*) FILTER (WHERE dm_sends.acted_at IS NOT NULL)"), Arel.sql("COUNT(*) FILTER (WHERE dm_sends.converted_at IS NOT NULL)"))
                   .to_h { |day, *numbers| [ day.to_date, numbers.map(&:to_i) ] }
      (first..today).map { |date| ShipDay.new(date: date, **%i[sent shipped clicked acted converted].zip(rows.fetch(date, [ 0, 0, 0, 0, 0 ])).to_h) }
    end

    # New each day (the day the person did it), and everyone who limited DMs by the end of the day (each counted once, on the day of the first of the three).
    def mute_days(first, today, window)
      muted = per_day(User.analytics_included.where(dm_muted_at: window), "users.dm_muted_at")
      critical = per_day(User.analytics_included.where(dm_critical_only_at: window), "users.dm_critical_only_at")
      opted = per_day(DmSend.where(test: false, opted_out_at: window).where("dm_sends.user_id IN (#{included_users})"), "dm_sends.opted_out_at", distinct: "dm_sends.user_id")
      earliest = AdminClock.sql_date("first_limited")
      first_limited = "SELECT LEAST(users.dm_muted_at, users.dm_critical_only_at, (SELECT MIN(opted_out_at) FROM dm_sends WHERE dm_sends.user_id = users.id AND dm_sends.test = FALSE)) AS first_limited " \
                      "FROM users WHERE #{Analytics::Exclusion.included_sql}"
      limited = ActiveRecord::Base.connection.select_rows("SELECT #{earliest}, COUNT(*) FROM (#{first_limited}) limits WHERE first_limited IS NOT NULL GROUP BY 1")
                                  .to_h { |day, count| [ day.to_date, count.to_i ] }
      before = limited.sum { |day, count| day < first ? count : 0 }
      running = before
      (first..today).map do |date|
        running += limited.fetch(date, 0)
        MuteDay.new(date: date, muted: muted.fetch(date, 0), critical_only: critical.fetch(date, 0), opted_out: opted.fetch(date, 0), limited: limited.fetch(date, 0), limited_total: running)
      end
    end

    def per_day(scope, column, distinct: nil)
      day = AdminClock.sql_date(column)
      scope.group(Arel.sql(day)).pluck(Arel.sql(day), Arel.sql(distinct ? "COUNT(DISTINCT #{distinct})" : "COUNT(*)")).to_h { |date, count| [ date.to_date, count.to_i ] }
    end

    def totals
      muted, critical = User.analytics_included.pick(Arel.sql("COUNT(*) FILTER (WHERE users.dm_muted_at IS NOT NULL)"), Arel.sql("COUNT(*) FILTER (WHERE users.dm_critical_only_at IS NOT NULL)"))
      opted = DmSend.where(test: false).where.not(opted_out_at: nil).where("dm_sends.user_id IN (#{included_users})").distinct.count(:user_id)
      limited = User.analytics_included.where("users.dm_muted_at IS NOT NULL OR users.dm_critical_only_at IS NOT NULL OR EXISTS (SELECT 1 FROM dm_sends WHERE dm_sends.user_id = users.id AND dm_sends.test = FALSE AND dm_sends.opted_out_at IS NOT NULL)").count
      { muted: muted.to_i, critical_only: critical.to_i, opted_out: opted, limited: limited }
    end
  end
end
