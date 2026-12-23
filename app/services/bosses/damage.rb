module Bosses
  # The damage a boss has taken: the hours on the ships people SUBMITTED to it, each times the damage multiplier it was stamped with at submit.
  # Coding alone never hurts the boss; shipping does. Derived, never stored. Aggregate only (a sum, no names).
  #
  # The unit is HP-seconds, what Boss#hp_seconds (hp * 3600) is measured in: a ship's seconds times its multiplier in thousandths, divided by
  # 1000 and floored ONCE over the whole sum (not per ship), so 3600 seconds at 11_000 is exactly 11 HP. BossMath turns it into percents and
  # `BossMath.to_hp` into HP for text.
  #
  # - Which ships: those with this boss's `boss_id` and status `submitted` or `approved` (Ship::WINDOW_STATUSES), plus a changes-needed ship whose boss had
  #   already fallen when it was sent back (`boss_counted`: it keeps its place in that kill). A draft has not been shipped,
  #   a withdrawn ship was taken back, and a rejected ship gave its window back: "Fix and ship again" submits the same hours as a NEW ship
  #   (stamped with whichever boss is live then), so counting rejected ones would hit a boss twice. Withdrawing or rejecting a ship leaves its
  #   `boss_id` for history, it just stops counting.
  # - How much: `COALESCE(approved_seconds, coded_seconds)`. Staff can only lower approved hours, so a reviewer lowering them lowers the damage
  #   (the multiplier on the ship never changes). The coin deflation never applies here (it is coins only).
  # - Not by date: a ship belongs to the boss that was live when it was submitted, whatever its timestamp says. The ship that killed a boss counts
  #   for that boss only (no overflow to the next).
  module Damage
    # The hours that hit the boss: approved (or coded) minus the part that already hit an earlier boss on a changes-needed ship that stayed in that
    # boss's damage (`boss_hit_seconds`, frozen at submit; 0 for every ship that is not a re-send).
    SECONDS = "GREATEST(COALESCE(ships.approved_seconds, ships.coded_seconds) - ships.boss_hit_seconds, 0)".freeze
    # bigint on purpose: 200 hours (720_000 seconds) at 14_000 milli overflows a 32-bit integer.
    WEIGHTED = "(#{SECONDS})::bigint * ships.damage_multiplier_milli".freeze

    module_function

    # HP-seconds dealt to the boss.
    def for(boss) = scaled(ships_in(boss))

    # The same ships' hours before any multiplier, in seconds (what a ship "was" before it hit a boss).
    def raw_seconds(boss) = BossMath.damage(ships_in(boss).sum(Arel.sql(SECONDS)).to_i)

    # One person's own multiplied damage to the boss, in HP-seconds like `for` (what the card says "you've dealt": `BossMath.to_hp` of it).
    def for_user(boss, user) = scaled(ships_in(boss).where(user_id: user.id))

    # One person's submitted and approved ships over every boss, as RAW hours shipped, in seconds. Not HP: what an hour is worth depends on the
    # multiplier of the day, so a profile shows "Hours shipped, all time". Ships from before the chain with no boss count here too.
    def all_time_for_user(user) = BossMath.damage(Ship.boss_damaging.where(user_id: user.id).sum(Arel.sql(SECONDS)).to_i)

    # How many fallen bosses this person earned the Boss slayer badge on: their own submitted or approved ships on that boss add up to at least
    # `slayer_seconds` RAW seconds (never multiplied). One grouped query. A ship submitted after a defeat belongs to the successor, so the badge
    # needs a ship before the kill.
    def slain_count(user, slayer_seconds: Config.current.slayer_seconds)
      Boss.where.not(defeated_at: nil)
          .joins(Boss.sanitize_sql_array([ "INNER JOIN ships ON ships.boss_id = bosses.id AND ships.user_id = ? AND (ships.status IN (?) OR (ships.status = 'changes_needed' AND ships.boss_counted))", user.id, Ship::WINDOW_STATUSES ]))
          .group("bosses.id").having("SUM(#{SECONDS}) >= ?", slayer_seconds).count.size
    end

    # The ships that count toward a boss. Never shown with names: callers only sum it.
    def ships_in(boss) = Ship.boss_damaging.where(boss_id: boss.id)

    def scaled(scope) = BossMath.damage(scope.sum(Arel.sql(WEIGHTED)).to_i / 1000)
    private_class_method :scaled
  end
end
