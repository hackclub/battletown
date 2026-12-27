class AddStaffStateToShipImages < ActiveRecord::Migration[8.1]
  def change
    add_column :ship_images, :staff_added, :boolean, null: false, default: false
    add_column :ship_images, :staff_removed, :boolean, null: false, default: false
    add_column :ship_images, :staff_position, :integer
  end
end
