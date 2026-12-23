# When a player finished or skipped the dashboard tour (coach marks), so it starts by itself once and never again on another device.
# Players who are already onboarded when this ships have seen the dashboard, so they count as having seen the tour (the gear menu's "Tour" replays it).
class AddDashboardTourSeenAtToUsers < ActiveRecord::Migration[8.1]
  def up
    add_column :users, :dashboard_tour_seen_at, :datetime
    execute "UPDATE users SET dashboard_tour_seen_at = now() WHERE onboarded_at IS NOT NULL"
  end

  def down
    remove_column :users, :dashboard_tour_seen_at
  end
end
