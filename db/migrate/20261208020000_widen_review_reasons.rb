class WidenReviewReasons < ActiveRecord::Migration[8.1]
  def change
    change_column :ships, :rejection_reason, :string, limit: 1000
    change_column :ships, :reviewer_ai_reason, :string, limit: 1000
  end
end
