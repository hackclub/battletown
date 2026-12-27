# What the reviewer answered on a ship, kept after the decision so the next ship of the project can start from the answers whose input has not changed.
class AddReviewRecordToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :review_record, :jsonb, default: {}, null: false
  end
end
