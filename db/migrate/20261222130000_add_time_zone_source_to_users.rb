# Where a player's time zone came from: "browser" or "address" (detected, may follow the browser again) or "chosen" (picked in Settings, never
# overwritten). NULL is a zone stored before this column: left alone unless it is blank or the UTC fallback.
class AddTimeZoneSourceToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :time_zone_source, :string, limit: 8
    add_check_constraint :users, "time_zone_source IN ('browser', 'address', 'chosen')", name: "users_time_zone_source_check"
  end
end
