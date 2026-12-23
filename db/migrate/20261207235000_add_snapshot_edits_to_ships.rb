class AddSnapshotEditsToShips < ActiveRecord::Migration[8.1]
  def change
    # What a reviewer corrected on the Snapshot tab (description, repo_url, demo_url). Internal only: the player's own ship keeps what they wrote, and
    # only staff pages and the Unified row read these (Ship#snapshot_value).
    add_column :ships, :snapshot_edits, :jsonb, default: {}, null: false
  end
end
