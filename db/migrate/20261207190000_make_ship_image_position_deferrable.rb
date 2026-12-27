# Reordering a ship's screenshots swaps their positions inside one transaction, which a plain unique index refuses halfway through. A unique
# constraint that may be deferred allows it (Admin::ShipImagesController#reorder defers it for that one transaction); everywhere else it checks at once, as before.
class MakeShipImagePositionDeferrable < ActiveRecord::Migration[8.1]
  def up
    remove_index :ship_images, name: "index_ship_images_on_ship_id_and_position"
    add_unique_constraint :ship_images, [ :ship_id, :position ], name: "ship_images_ship_id_position_key", deferrable: :immediate
  end

  def down
    remove_unique_constraint :ship_images, name: "ship_images_ship_id_position_key"
    add_index :ship_images, [ :ship_id, :position ], unique: true, name: "index_ship_images_on_ship_id_and_position"
  end
end
