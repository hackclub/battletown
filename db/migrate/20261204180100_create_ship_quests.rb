# A quest a player attached to a ship. The reviewer ticks it at approval (`confirmed_at`), and only a confirmed one pays, through its own
# ledger row (`coin_transaction_id`). A quest counts once per person: the partial unique index lets a user have at most one confirmed
# row per quest, so even two ships approved at the same moment cannot both pay it.
class CreateShipQuests < ActiveRecord::Migration[8.1]
  def change
    create_table :ship_quests do |t|
      t.references :ship, null: false, foreign_key: { on_delete: :cascade }
      t.references :quest, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.datetime :confirmed_at
      t.references :coin_transaction, foreign_key: { on_delete: :cascade }
      t.timestamps
    end
    add_index :ship_quests, %i[ship_id quest_id], unique: true
    add_index :ship_quests, %i[user_id quest_id], unique: true, where: "confirmed_at IS NOT NULL", name: "index_ship_quests_one_confirmed_per_user"
    add_check_constraint :ship_quests, "coin_transaction_id IS NULL OR confirmed_at IS NOT NULL", name: "ship_quests_paid_means_confirmed_check"
  end
end
