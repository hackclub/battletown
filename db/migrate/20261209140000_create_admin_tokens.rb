# A staff member's personal token for the admin MCP server (AdminMcp, POST /admin/mcp). Only the SHA-256 of the token is kept, so the token itself
# is shown once, when it is made. Revoking sets revoked_at; a token is never deleted while its owner exists. The database deletes a person's tokens
# with them (ON DELETE CASCADE). After Save Point's admin_tokens.
class CreateAdminTokens < ActiveRecord::Migration[8.1]
  def change
    create_table :admin_tokens do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :name, null: false, limit: 60
      t.string :token_digest, null: false, limit: 64
      t.datetime :last_used_at
      t.datetime :revoked_at
      t.timestamps
    end
    add_index :admin_tokens, :token_digest, unique: true
  end
end
