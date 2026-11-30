module Bosses
  # The damage a boss has taken: the coded hours on the ships people SUBMITTED during its week. Coding alone never hurts
  # the boss; shipping does. Derived, never stored. Aggregate only (a sum, no names).
  #
  # - Which ships: status `submitted` or `approved` (Ship::WINDOW_STATUSES). A draft has not been shipped, a withdrawn ship
  #   was taken back, and a rejected ship gave its window back: "Fix and ship again" submits the same hours as a NEW ship,
  #   so counting rejected ones would hit the boss twice.
  # - How much: `COALESCE(approved_seconds, coded_seconds)`. Staff can only lower approved hours, so a reviewer lowering
  #   them lowers the damage. The coin deflation never applies here (it is coins only).
  # - Which window: `submitted_at` against the boss's window (Boss#window), an instant range, the same for everybody: a boss on
  #   schedule takes hits from Friday 00:00 UTC up to, not including, the next Friday 00:00 UTC. A boss that spawned early starts
  #   at the instant it spawned, and one whose successor spawned stops at that instant: a ship before the spawn never hits the
  #   new boss, and the ship that killed a boss counts for that boss only (no overflow carries over). A boss with no successor
  #   keeps taking hits until its week ends, a defeated one included (the Boss slayer badge).
  # - Floored at zero (cannot go below it anyway).
  module Damage
    SECONDS = "COALESCE(ships.approved_seconds, ships.coded_seconds)".freeze

    module_function

    def for(boss) = BossMath.damage(ships_in(boss).sum(Arel.sql(SECONDS)))

    # One person's own ships in the boss's window (what the card calls "you've dealt").
    def for_user(boss, user) = BossMath.damage(ships_in(boss).where(user_id: user.id).sum(Arel.sql(SECONDS)))

    # One person's damage over every boss week so far (all their submitted and approved ships, whichever week). A single sum;
    # it is what a profile shows as "all-time".
    def all_time_for_user(user) = BossMath.damage(Ship.where(status: Ship::WINDOW_STATUSES, user_id: user.id).sum(Arel.sql(SECONDS)))

    # How many fallen bosses this person earned the Boss slayer badge on: their own submitted or approved ships inside the boss's
    # window add up to at least `slayer_seconds`. One grouped query (each boss week against this person's ships).
    def slain_count(user, slayer_seconds: Config.current.slayer_seconds)
      Boss.where.not(defeated_at: nil)
          .joins(Boss.sanitize_sql_array([ "INNER JOIN ships ON ships.user_id = ? AND ships.status IN (?) AND ships.submitted_at >= #{Boss::WINDOW_START_SQL} " \
                                          "AND ships.submitted_at < #{Boss::WINDOW_END_SQL}", user.id, Ship::WINDOW_STATUSES ]))
          .group("bosses.id").having("SUM(#{SECONDS}) >= ?", slayer_seconds).count.size
    end

    # The ships that count toward a boss. Never shown with names: callers only sum it.
    def ships_in(boss) = Ship.where(status: Ship::WINDOW_STATUSES, submitted_at: window_times(boss))

    # The instants a boss takes hits, [from, to) (Boss#window). For a boss that never spawned early nor was closed this is its dates
    # as a UTC time range: [Friday 00:00, next Friday 00:00).
    def window_times(boss) = boss.window


    # The old name (a boss's week was its window).
    def week_times(boss) = window_times(boss)
  end
end
