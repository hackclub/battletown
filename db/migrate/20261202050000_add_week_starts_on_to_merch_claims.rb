# A merch-track claim belongs to a calendar WEEK (the Friday it starts on), not to a boss: bosses are no longer scheduled per week
# (Game::Weeks owns the calendar). This is the first step of the boss chain release and it runs before any other, so no later step can
# lose a claim (merch_claims.boss_id is ON DELETE CASCADE).
#
# Expand only: `boss_id` stays (old pods still write it during a rolling deploy, and the contract release drops it), but it can no longer be
# required, because the new code never sets it. A claim an old pod writes has no `week_starts_on`; the cutover (Bosses::Cutover) runs the
# same backfill again for those.
class AddWeekStartsOnToMerchClaims < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # A claim's week is its boss's first day (a Friday, as every boss week is). Only claims still without a week.
  BACKFILL = <<~SQL.squish.freeze
    UPDATE merch_claims SET week_starts_on = bosses.starts_on
    FROM bosses
    WHERE bosses.id = merch_claims.boss_id AND merch_claims.week_starts_on IS NULL AND bosses.starts_on IS NOT NULL
  SQL

  def self.backfill_sql = BACKFILL

  def up
    add_column :merch_claims, :week_starts_on, :date, if_not_exists: true
    change_column_null :merch_claims, :boss_id, true
    execute self.class.backfill_sql
    unmapped = select_value("SELECT COUNT(*) FROM merch_claims WHERE boss_id IS NOT NULL AND week_starts_on IS NULL").to_i
    raise "#{unmapped} merch claims have no week after the backfill; refusing to continue" if unmapped.positive?

    add_check_constraint :merch_claims, "week_starts_on IS NULL OR EXTRACT(DOW FROM week_starts_on) = 5", name: "merch_claims_week_friday_check",
                                        if_not_exists: true
    add_index :merch_claims, %i[user_id week_starts_on], unique: true, name: "index_merch_claims_on_user_id_and_week_starts_on",
                                                         algorithm: :concurrently, if_not_exists: true
  end

  def down
    # A claim written by the new code has no boss, so the old NOT NULL cannot come back until those are gone.
    if select_value("SELECT COUNT(*) FROM merch_claims WHERE boss_id IS NULL").to_i.positive?
      raise ActiveRecord::IrreversibleMigration, "merch claims exist that belong to a week and have no boss"
    end

    remove_index :merch_claims, name: "index_merch_claims_on_user_id_and_week_starts_on", if_exists: true
    remove_check_constraint :merch_claims, name: "merch_claims_week_friday_check", if_exists: true
    change_column_null :merch_claims, :boss_id, false
    remove_column :merch_claims, :week_starts_on, if_exists: true
  end
end
