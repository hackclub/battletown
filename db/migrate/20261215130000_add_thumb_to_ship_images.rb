# A small WebP rendition of each ship screenshot (about 256px on the long edge) kept in the row, so a list that shows a 64 to 128px tile does not fetch the full
# 1600px picture. Nullable with no default: older rows have none and get theirs the first time it is asked for (ShipImagesController). The row owns it, so the
# ship's ON DELETE CASCADE removes it with the picture and nothing in R2 has to be cleaned up.
class AddThumbToShipImages < ActiveRecord::Migration[8.1]
  def change
    add_column :ship_images, :thumb, :binary
  end
end
