class AddApprovedHoursReasonToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :approved_hours_reason, :string, limit: 300
  end
end
