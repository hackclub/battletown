# A ship sent back for changes keeps its to-do list in `rejection_reason` (joined), and a review can fail many checks, so it needs room (Ship::CHANGES_MAX).
# A rejection's reason stays at most 1000 characters (Ship::REASON_MAX, checked by the model). Going back needs every value to fit 1000 again.
class WidenShipsRejectionReasonForToDoLists < ActiveRecord::Migration[8.1]
  def up
    change_column :ships, :rejection_reason, :string, limit: 4000
    add_check_constraint :ships, "status::text <> 'rejected' OR char_length(rejection_reason) <= 1000", name: "ships_rejected_reason_length_check"
  end

  def down
    remove_check_constraint :ships, name: "ships_rejected_reason_length_check"
    change_column :ships, :rejection_reason, :string, limit: 1000
  end
end
