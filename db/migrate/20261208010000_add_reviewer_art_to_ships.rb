class AddReviewerArtToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :reviewer_art_hours, :decimal, precision: 6, scale: 2
  end
end
