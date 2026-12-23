# Ops watchdog (Ops::Watchdog): which build each scheduled run used, and a small key/value table for what the watchdog must remember between runs.
#
# job_runs.revision: the code revision the process ran (Ops::Revision.current), nil for rows written before this column or by a build that cannot say.
# ops_states: `web_revision` (the revision the web process booted on, and when it changed) and `alert:<problem>` (when a problem was last sent to staff,
# so one problem alerts at most once a day). Holds no person's data.
#
# Expand-only: a nullable column and a new table. Old pods never read or write either.
class AddOpsWatchdog < ActiveRecord::Migration[8.1]
  def change
    add_column :job_runs, :revision, :string, limit: 40
    create_table :ops_states do |t|
      t.string :key, limit: 120, null: false
      t.string :value, limit: 500
      t.datetime :changed_at
      t.timestamps
    end
    add_index :ops_states, :key, unique: true
  end
end
