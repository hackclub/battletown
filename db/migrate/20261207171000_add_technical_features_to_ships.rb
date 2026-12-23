class AddTechnicalFeaturesToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :technical_features, :text
  end
end
