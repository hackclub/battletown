class AddCarryDroppedAtToShipQuests < ActiveRecord::Migration[8.1]
  # Set on the row of a sent-back or withdrawn ship when the player removes that quest from a later ship form, so it is not carried again.
  def change
    add_column :ship_quests, :carry_dropped_at, :datetime
  end
end
