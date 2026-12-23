# What a reviewer says to the player when approving a ship ("i love this so much, good work!"). Optional, plain text, approved ships only.
class AddApprovalMessageToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :approval_message, :string, limit: 700
    add_check_constraint :ships, "approval_message IS NULL OR (status::text = 'approved' AND char_length(btrim(approval_message)) >= 1)", name: "ships_approval_message_check"
  end
end
