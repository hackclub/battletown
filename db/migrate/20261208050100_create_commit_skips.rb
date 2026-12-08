# "Skip for now" on a commit mark: one row per player, local day and mark (1 = the first hour of coding, 2 = the second...), so a player is never stuck
# on the "Time to commit" step. Nothing else is stored.
class CreateCommitSkips < ActiveRecord::Migration[8.1]
  def change
    create_table :commit_skips do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.date :day, null: false
      t.integer :mark, null: false
      t.timestamps
    end

    add_index :commit_skips, %i[user_id day mark], unique: true
    add_check_constraint :commit_skips, "mark BETWEEN 1 AND 24", name: "commit_skips_mark_check"
  end
end
