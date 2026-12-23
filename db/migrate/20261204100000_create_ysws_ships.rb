# A local copy of a YSWS program's approved ships (Crescent first), so sign-in, onboarding and the dashboard match a person's email against this
# table and never ask Airtable. YswsImport::Sync fills it from the Unified YSWS base in the background, upserting by record id.
class CreateYswsShips < ActiveRecord::Migration[8.1]
  def change
    create_table :ysws_ships do |t|
      t.string :ysws, limit: 40, null: false
      t.string :record_id, limit: 40, null: false
      t.string :email, limit: 254, null: false # trimmed and lowercased
      t.string :title, limit: 100, null: false
      t.text :description
      t.string :code_url, limit: 300
      t.string :playable_url, limit: 300
      t.date :approved_on
      t.decimal :hours, precision: 7, scale: 2
      t.binary :screenshot # re-encoded WebP, fetched by the sync because Airtable's links expire within hours
      t.datetime :screenshot_tried_at
      t.datetime :synced_at, null: false
      t.timestamps
    end
    add_index :ysws_ships, %i[ysws record_id], unique: true
    add_index :ysws_ships, %i[ysws email]
    add_check_constraint :ysws_ships, "screenshot IS NULL OR octet_length(screenshot) <= 5000000", name: "ysws_ships_screenshot_size_check"
  end
end
