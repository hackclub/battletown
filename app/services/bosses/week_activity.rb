module Bosses
  # The seconds everybody shipped in one calendar week (Friday to Thursday, UTC), frozen the first time anything needs it.
  #
  # The boss multiplier reads the PREVIOUS week's total. That total can change after the week (an approval that lowers hours, a withdrawal),
  # which would give two ships of the same week different multipliers, so it is written once to `week_activities` and never recomputed. The
  # write is one INSERT ... SELECT ... ON CONFLICT DO NOTHING, so two ships racing for the same week agree on one number. A week that has not
  # ended yet is never frozen (its total is still growing); asking for one just sums it. An aggregate over all players and all bosses: no
  # person in it.
  module WeekActivity
    FREEZE_SQL = <<~SQL.squish.freeze
      INSERT INTO week_activities (week_starts_on, shipped_seconds, created_at)
      SELECT CAST(:week AS date), COALESCE(SUM(#{Damage::SECONDS}), 0), now() FROM ships
      WHERE ships.status IN (:statuses) AND ships.submitted_at >= :from AND ships.submitted_at < :to
      ON CONFLICT (week_starts_on) DO NOTHING
    SQL

    module_function

    # Seconds on the submitted and approved ships whose `submitted_at` is inside the week. 0 before the event started (there is no week
    # before the first one, and nothing is stored for it).
    def seconds_for(week, now: Time.current)
      return 0 if week.starts_on < Game::Weeks.event_start
      return sum_for(week) if week.window.end > now

      ::WeekActivity.where(week_starts_on: week.starts_on).pick(:shipped_seconds) || freeze_week(week)
    end

    # Writes the figure unless somebody already did, then reads the one that won.
    def freeze_week(week)
      Ship.connection.execute(Ship.sanitize_sql_array([ FREEZE_SQL, bounds(week).merge(week: week.starts_on) ]))
      ::WeekActivity.where(week_starts_on: week.starts_on).pick(:shipped_seconds)
    end

    def sum_for(week)
      Ship.where(status: Ship::WINDOW_STATUSES, submitted_at: week.window).sum(Arel.sql(Damage::SECONDS)).to_i
    end

    def bounds(week) = { statuses: Ship::WINDOW_STATUSES, from: week.window.begin.utc, to: week.window.end.utc }
    private_class_method :freeze_week, :sum_for, :bounds
  end
end
