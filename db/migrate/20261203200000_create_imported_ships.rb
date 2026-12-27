# Ships someone made in another Hack Club YSWS (Crescent first, Terra later), matched to their account by email and copied here at match time,
# so the picker, the Projects page and staff never depend on Airtable being up. Additive only: a new table nothing else reads yet, so an
# older pod is unaffected. The screenshot is kept as bytes because Airtable's attachment links expire within hours.
class CreateImportedShips < ActiveRecord::Migration[8.1]
  def change
    create_table :imported_ships do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :ysws, limit: 40, null: false
      t.string :record_id, limit: 40, null: false
      t.string :title, limit: 100, null: false
      t.text :description
      t.string :code_url, limit: 300
      t.string :playable_url, limit: 300
      t.binary :screenshot
      t.date :approved_on
      t.decimal :hours, precision: 7, scale: 2
      t.references :project, null: true, foreign_key: { on_delete: :cascade } # the Battle Town project made from it (the ship goes with its project, like every table that hangs off a project)
      t.datetime :picked_at
      t.datetime :declined_at
      t.timestamps
    end
    add_index :imported_ships, %i[ysws record_id], unique: true
    add_index :imported_ships, %i[user_id ysws]
    add_check_constraint :imported_ships, "screenshot IS NULL OR octet_length(screenshot) <= 5000000", name: "imported_ships_screenshot_size_check"
  end
end
