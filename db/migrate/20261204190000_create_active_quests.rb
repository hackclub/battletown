# A quest a player has set active on the dashboard: it is preselected (and still editable) on their next ship. Nothing is paid or counted for it;
# the ship_quests row made when the ship is saved is what a reviewer confirms. Rows go with the user or the quest (ON DELETE CASCADE), and one
# quest can be active once per player.
class CreateActiveQuests < ActiveRecord::Migration[8.1]
  def change
    create_table :active_quests do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :quest, null: false, foreign_key: { on_delete: :cascade }
      t.datetime :created_at, null: false
    end
    add_index :active_quests, %i[user_id quest_id], unique: true
  end
end
