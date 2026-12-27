# When a ship screenshot was uploaded under the copy that says the first screenshot goes to Hack Club with an approved ship (the ship form while
# the `unified_airtable` push is on). Screenshots uploaded before, under "Only you and the Battletown review team can see these", have none and are
# never sent to the YSWS submission base (UnifiedYsws::Sources). Additive: one nullable column, no backfill (an old upload never gets consent here).
class AddHackClubConsentToShipImages < ActiveRecord::Migration[8.1]
  def change
    add_column :ship_images, :hack_club_consent_at, :datetime
  end
end
