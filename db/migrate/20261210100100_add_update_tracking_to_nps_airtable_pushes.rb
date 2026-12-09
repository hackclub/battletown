# The NPS push can now update the one Airtable row of a day's entry when the person adds to it (app/services/nps/airtable_push.rb).
#
# - `update_requested_at`: the entry changed after its row was created (or while its create was on the way), so the row needs the latest
#   values. Cleared once an update has carried them. NULL means Airtable has what Battletown has.
# - `synced_at`: when the last update reached Airtable (`sent_at` stays the time of the create).
#
# No person and no text, as before.
class AddUpdateTrackingToNpsAirtablePushes < ActiveRecord::Migration[8.1]
  def change
    add_column :nps_airtable_pushes, :update_requested_at, :datetime
    add_column :nps_airtable_pushes, :synced_at, :datetime
    add_index :nps_airtable_pushes, :update_requested_at, where: "update_requested_at IS NOT NULL"
  end
end
