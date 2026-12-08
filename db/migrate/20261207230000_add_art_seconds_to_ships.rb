class AddArtSecondsToShips < ActiveRecord::Migration[8.1]
  def change
    # Hackatime's "designing" plus "timelapsing" (Lapse) seconds on the ship's window; lapse_seconds is the Lapse part (nil = unknown).
    add_column :ships, :art_seconds, :bigint
    add_column :ships, :lapse_seconds, :bigint
  end
end
