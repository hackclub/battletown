# Coins an approved ship earned while its boss was still alive, held until that boss ends (flag `coin_hold`, Coins::Hold). A hold is the ledger row that
# will be written later: same kind, amount, reference, note and idempotency key. The ledger stays append-only; releasing writes the real row and stamps
# `released_at` and `coin_transaction_id` here. A hold goes with its ship or user (ON DELETE CASCADE), which cancels it; the boss is kept (RESTRICT).
class CreateCoinHolds < ActiveRecord::Migration[8.1]
  def change
    create_table :coin_holds, if_not_exists: true do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :ship, null: false, foreign_key: { on_delete: :cascade }, index: true
      t.references :boss, null: false, foreign_key: { on_delete: :restrict }, index: false
      t.references :ship_quest, foreign_key: { on_delete: :nullify }, index: false
      t.string :kind, null: false
      t.integer :amount, null: false
      t.string :idempotency_key, limit: 120, null: false
      t.string :reference_type, limit: 60
      t.bigint :reference_id
      t.string :note, limit: 200
      t.string :created_by, limit: 40
      t.datetime :created_at, null: false
      t.datetime :released_at
      t.references :coin_transaction, foreign_key: { on_delete: :nullify }, index: false
      t.index :idempotency_key, unique: true
      t.index %i[user_id released_at], name: "index_coin_holds_on_user_id_and_released_at"
      t.index :boss_id, where: "released_at IS NULL", name: "index_coin_holds_unreleased_on_boss_id"
      t.check_constraint "amount > 0", name: "coin_holds_amount_check"
      t.check_constraint "kind IN ('ship_approval', 'streak_bonus', 'quest_reward', 'team_bonus')", name: "coin_holds_kind_check"
    end
  end
end
