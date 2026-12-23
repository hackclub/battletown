module Ships
  # The seconds of a window that already hit a boss on an earlier ship: a changes-needed ship whose boss had fallen (`boss_counted`) stays in that boss's
  # damage, and its hours go out again with the fix. Per date, the most any such ship held there, never more than this window holds. Frozen on the ship
  # (`boss_hit_seconds`) by Ships::Submit, and worked out again by Ships::DoubleClaimFloor when it changes a waiting ship's hours.
  module BossHit
    module_function

    # `seconds_by_date` is { Date => seconds } (or ISO-date keys).
    def seconds(user_id:, project_id:, names:, seconds_by_date:)
      earlier = Ship.boss_counted_overlapping(user_id: user_id, project_id: project_id, names: names, extra: [ :daily_seconds ])
      return 0 if earlier.empty?

      held = earlier.each_with_object(Hash.new(0)) { |(_, _, daily), by_date| daily.each { |date, seconds| by_date[date] = [ by_date[date], seconds.to_i ].max } }
      seconds_by_date.sum { |date, seconds| [ seconds, held[date.respond_to?(:iso8601) ? date.iso8601 : date.to_s] ].min }
    end
  end
end
