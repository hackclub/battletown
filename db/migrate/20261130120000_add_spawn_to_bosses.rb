# The next boss spawns as soon as the old one dies. A boss's damage window used to be its calendar week (starts_on 00:00 UTC to
# ends_on + 1 00:00 UTC); it becomes an instant window, so a boss can start early and its predecessor can stop taking hits at that
# moment.
#
# Two nullable columns, no default (every boss keeps NULL in both, so its window is byte for byte what it was), plus one small data step for
# the bosses that are defeated and still waiting for their week to end at deploy time (see KEEP_WAITING_BOSSES):
#
# - spawned_at: the instant a boss was spawned EARLY (its predecessor's defeat). NULL for a boss that starts on schedule.
# - closed_at: the instant a DEFEATED boss stopped taking hits because its successor spawned (equal to the successor's spawned_at).
#   It is its own column, not defeated_at, because ships submitted after a defeat but inside its week have always counted for that boss
#   and for its Boss slayer badges: ending the window at defeated_at would rewrite the history of every boss that has fallen.
#
# Window = [COALESCE(spawned_at, starts_on 00:00), COALESCE(closed_at, ends_on + 1 00:00)), all UTC.
class AddSpawnToBosses < ActiveRecord::Migration[8.1]
  # A boss that fell earlier this week, before this feature existed, stays on the stage until its own Friday-to-Thursday week ends, as it did
  # when it fell. Without this, the first hackatime:sync after the deploy would treat it as "waiting for a successor" (defeated, not closed, week
  # still open) and spawn next week's boss early, unannounced, and ships would stop counting for the fallen boss. Closing its window at its
  # natural end changes no number (that is exactly where the window ended anyway) and tells Bosses::Spawn it has no early successor to wait for.
  # Only bosses whose week is still open are touched; a boss defeated from now on is closed by the spawn itself.
  KEEP_WAITING_BOSSES = <<~SQL.squish.freeze
    UPDATE bosses SET closed_at = (ends_on + 1)::timestamp
    WHERE defeated_at IS NOT NULL AND closed_at IS NULL AND spawned_at IS NULL
      AND defeated_at <= (ends_on + 1)::timestamp
      AND (ends_on + 1)::timestamp > ?
  SQL

  def self.keep_waiting_bosses_sql(now) = ActiveRecord::Base.sanitize_sql_array([ KEEP_WAITING_BOSSES, now.utc ])

  def change
    change_table :bosses, bulk: true do |t|
      t.datetime :spawned_at
      t.datetime :closed_at
    end

    # An early spawn is never later than the scheduled start (<=, not <: it can land exactly on midnight).
    add_check_constraint :bosses, "spawned_at IS NULL OR spawned_at <= starts_on::timestamp", name: "bosses_spawned_early_check"
    # Only a defeated boss can be closed, never before its defeat and never after its own end.
    add_check_constraint :bosses, "closed_at IS NULL OR (defeated_at IS NOT NULL AND closed_at >= defeated_at AND closed_at <= (ends_on + 1)::timestamp)",
                         name: "bosses_closed_check"
    # A window is never empty or upside down.
    add_check_constraint :bosses, "COALESCE(spawned_at, starts_on::timestamp) < COALESCE(closed_at, (ends_on + 1)::timestamp)", name: "bosses_window_check"
    # The database itself refuses two bosses live at the same instant: the last line of defence for "exactly one successor".
    # (bosses_no_overlap, on calendar dates, stays: it is the staff-facing week rule.)
    add_exclusion_constraint :bosses, "tsrange(COALESCE(spawned_at, starts_on::timestamp), COALESCE(closed_at, (ends_on + 1)::timestamp), '[)') WITH &&",
                             using: :gist, name: "bosses_windows_no_overlap"

    reversible do |direction|
      direction.up { execute self.class.keep_waiting_bosses_sql(Time.current) }
    end
  end
end
