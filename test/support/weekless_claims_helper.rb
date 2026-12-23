require "test_helper"

# Merch claims an old pod wrote after the boss chain cutover: a boss and no week (the models ignore both columns, so these are raw rows),
# next to the claims a new pod writes (a week and no boss).
module WeeklessClaimsHelper
  WEEKLESS_WEEK = Date.new(2026, 11, 27)

  def weekless_sql = ActiveRecord::Base.connection

  # Only one boss may be live (`bosses_one_live`), so a second one has to be ended.
  def legacy_boss(starts_on: WEEKLESS_WEEK, ended: false)
    now = Time.utc(2026, 12, 1, 12)
    row = { name: "Legacy", hp: 500, hp_per_hour_milli: 1000, number: 1000 + Boss.count, spawned_at: starts_on.in_time_zone("UTC"), starts_on: starts_on,
            ends_on: starts_on + 6, hp_seconds: 500 * 3600, art_key: "placeholder", ended_at: (starts_on.in_time_zone("UTC") + 6.days if ended), created_at: now, updated_at: now }
    weekless_sql.execute("INSERT INTO bosses (#{row.keys.join(', ')}) VALUES (#{row.values.map { |value| weekless_sql.quote(value) }.join(', ')}) RETURNING id").getvalue(0, 0).to_i
  end

  # The inserts use `execute`, not select_value: only a write clears the query cache a request earlier in the same test may have filled.
  # status "fulfilled" also sets fulfilled_at, "cancelled" cancelled_at (the table checks both).
  def raw_claim(user, boss_id: nil, week: nil, status: "requested", item: "Sticker", claimed_at: Time.utc(2026, 11, 28, 12))
    fulfilled = status == "fulfilled" ? weekless_sql.quote(claimed_at + 1.day) : "NULL"
    cancelled = status == "cancelled" ? weekless_sql.quote(claimed_at + 1.day) : "NULL"
    weekless_sql.execute("INSERT INTO merch_claims (user_id, boss_id, week_starts_on, item_key, item_name, status, claimed_at, fulfilled_at, cancelled_at, created_at, updated_at) " \
                     "VALUES (#{user.id}, #{boss_id || 'NULL'}, #{week ? weekless_sql.quote(week) : 'NULL'}, #{weekless_sql.quote(item.downcase)}, #{weekless_sql.quote(item)}, #{weekless_sql.quote(status)}, " \
                     "#{weekless_sql.quote(claimed_at)}, #{fulfilled}, #{cancelled}, now(), now()) RETURNING id").getvalue(0, 0).to_i
  end

  def claim_row(id) = weekless_sql.select_one("SELECT * FROM merch_claims WHERE id = #{id.to_i}")
end
