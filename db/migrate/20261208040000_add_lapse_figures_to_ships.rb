class AddLapseFiguresToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :reviewer_lapse_hours, :decimal, precision: 6, scale: 2
    add_column :ships, :reviewer_lapse_coding_hours, :decimal, precision: 6, scale: 2
  end
end
