class AddNoteToShipQuests < ActiveRecord::Migration[8.1]
  def change
    add_column :ship_quests, :note, :text
  end
end
