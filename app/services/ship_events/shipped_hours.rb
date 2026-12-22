module ShipEvents
  # The hours people shipped in an event, the one count behind ShipEvents::Progress (one person) and ShipEvents::Standings (everyone).
  #
  # A ship counts when it was SUBMITTED inside [starts_at, ends_at), whatever the review said: waiting, approved, rejected and sent back all count, with
  # the hours that were shipped (not the hours approved). Drafts were never shipped, and a withdrawn ship was taken back by the player, so neither counts.
  #
  # An hour counts once. A ship sent back for changes gives its hours back, so the ship that fixes it holds them again. The rest hold on to theirs, and no two
  # of those share an hour (Ships::Window). So for each project and day: a ship's own seconds plus those of the earlier ships that still hold theirs is what
  # had been shipped by then, and the highest of these is the day's distinct time.
  module ShippedHours
    # Rows of (user_id, shipped). Binds :starts_at and :ends_at.
    SQL = <<~SQL.squish.freeze
      SELECT days.user_id, SUM(days.seconds)::bigint AS shipped
      FROM (
        SELECT by_ship.user_id, MAX(by_ship.seconds + by_ship.held_before) AS seconds
        FROM (
          SELECT s.user_id, s.project_id, day.key AS date, day.value::bigint AS seconds,
                 COALESCE(SUM(day.value::bigint) FILTER (WHERE s.status <> 'changes_needed' OR s.hours_spent)
                          OVER (PARTITION BY s.project_id, day.key ORDER BY s.submitted_at, s.id ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS held_before
          FROM ships s CROSS JOIN LATERAL jsonb_each_text(s.daily_seconds) AS day
          WHERE s.status IN ('submitted', 'approved', 'rejected', 'changes_needed') AND s.submitted_at >= :starts_at AND s.submitted_at < :ends_at
        ) by_ship
        GROUP BY by_ship.user_id, by_ship.project_id, by_ship.date
      ) days
      GROUP BY days.user_id
    SQL

    # The same for one person (binds :user_id too), so the poll reads only their ships.
    SQL_FOR_USER = SQL.sub("s.submitted_at >= :starts_at", "s.user_id = :user_id AND \\0").freeze
  end
end
