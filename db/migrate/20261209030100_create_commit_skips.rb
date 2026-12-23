# "Skip for now" in the commit pop-up: one row per skip (a player, the project they skipped on and when). A skip starts the project's uncommitted-time
# clock over, exactly as a commit found on GitHub does, so a player is never stuck on the commit step. Nothing else is stored.
class CreateCommitSkips < ActiveRecord::Migration[8.1]
  def change
    create_table :commit_skips do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :project, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.timestamps
    end

    add_index :commit_skips, %i[user_id project_id created_at]
  end
end
