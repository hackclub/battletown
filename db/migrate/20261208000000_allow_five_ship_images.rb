class AllowFiveShipImages < ActiveRecord::Migration[8.1]
  def change
    remove_check_constraint :ship_images, name: "ship_images_position_check", validate: true, if_exists: true
    add_check_constraint :ship_images, '"position" >= 1 AND "position" <= 5', name: "ship_images_position_check"
  end
end
