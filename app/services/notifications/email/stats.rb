module Notifications
  module Email
    # Aggregates for /admin/email: how many email rows were created per week, by status. Counts only (never an address,
    # a name or an id). Weeks run Friday to Thursday like the event weeks (Game::Weeks), in UTC, newest first; one grouped query.
    # Finished rows are pruned after `retention_days` (config/notifications.yml), so older weeks fill in only as far as
    # that. Rows for staff, simulated players and listed testers (User.analytics_included) are not counted.
    module Stats
      WEEKS = 8
      Week = Data.define(:starts_on, :ends_on, :counts, :total, :partial) do
        def count(status) = counts.fetch(status, 0)
      end

      # Postgres: the Friday on or before created_at's UTC date.
      WEEK_START_SQL = Game::Weeks.sql_week_start("created_at").freeze

      module_function

      def weekly(today: Time.current.utc.to_date, weeks: WEEKS)
        listed = Game::Weeks.recent(weeks, today: today).reverse
        first_start = listed.last.starts_on
        grouped = Notification.where(user_id: User.analytics_included.select(:id)).where(channel: Email::CHANNEL, created_at: first_start.beginning_of_day..).group(Arel.sql(WEEK_START_SQL), :status).count
        by_week = grouped.each_with_object(Hash.new { |hash, key| hash[key] = {} }) do |((start, status), count), memo|
          memo[start.to_date][status] = count
        end

        listed.each_with_index.map do |week, index|
          counts = by_week.fetch(week.starts_on, {})
          Week.new(starts_on: week.starts_on, ends_on: week.ends_on, counts: counts, total: counts.values.sum, partial: index.zero?)
        end
      end
    end
  end
end
