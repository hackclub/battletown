# What the NEXT boss gets: its health in HP and its base rate (HP per shipped hour, in thousandths). A single row (id 1, the database checks
# it), edited at /admin/bosses. The boss that is live keeps the health and rate it was spawned with; a change only reaches the next spawn,
# which reads the row WITHOUT locking it, so a spawn never waits for an admin edit. `names_seeded_at` records that the default silly names
# were added once (Bosses::Seed), so a name staff deleted never comes back. `lock_version` makes two admins saving at once a friendly
# "someone else changed it".
class BossSetting < ApplicationRecord
  ID = 1

  validates :next_hp, numericality: { only_integer: true, in: Boss::HP_RANGE }
  validates :next_hp_per_hour_milli, numericality: { only_integer: true, in: Boss::HP_PER_HOUR_MILLI_RANGE }

  # The row, created from config/game.yml (boss.start_hp, boss.start_hp_per_hour) the first time anyone asks. Race-safe: two callers on an
  # empty table both INSERT ... ON CONFLICT DO NOTHING and then read the one row.
  def self.current
    find_by(id: ID) || begin
      config = Bosses::Config.current
      connection.execute(
        "INSERT INTO boss_settings (id, next_hp, next_hp_per_hour_milli, lock_version, created_at, updated_at) " \
        "VALUES (#{ID}, #{config.start_hp.to_i}, #{config.start_hp_per_hour_milli.to_i}, 0, now(), now()) ON CONFLICT (id) DO NOTHING"
      )
      find(ID)
    end
  end

  # Whole HP an hour, or a decimal (up to three places) when the rate is not a whole number: 10_000 is "10", 13_500 is "13.5".
  def self.format_rate(milli) = (BigDecimal(milli) / 1000).to_s("F").sub(/\.0\z/, "")

  def next_hp_per_hour = self.class.format_rate(next_hp_per_hour_milli)
end
