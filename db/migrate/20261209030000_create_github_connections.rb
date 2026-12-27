# A player's voluntary link to their GitHub account (OAuth), used only to see whether they committed today (the commit mark on the dashboard).
# Minimal on purpose: the GitHub user id and login, the encrypted access token (the model encrypts it, so the column holds ciphertext) and a few
# timestamps. Deleted with the user (ON DELETE CASCADE). Allowlists and lengths are written out literally so the migration keeps working if the model changes.
class CreateGithubConnections < ActiveRecord::Migration[8.1]
  def change
    create_table :github_connections do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.string :github_uid, null: false
      t.string :login, null: false
      t.text :access_token, null: false
      t.string :scopes, null: false, default: ""
      t.datetime :connected_at, null: false
      t.boolean :needs_reconnect, null: false, default: false
      t.timestamps
    end

    add_index :github_connections, :github_uid, unique: true
    add_check_constraint :github_connections, "char_length(github_uid) BETWEEN 1 AND 40", name: "github_connections_uid_length_check"
    add_check_constraint :github_connections, "char_length(login) BETWEEN 1 AND 39", name: "github_connections_login_length_check"
    add_check_constraint :github_connections, "char_length(scopes) <= 100", name: "github_connections_scopes_length_check"
    add_check_constraint :github_connections, "char_length(access_token) <= 4000", name: "github_connections_access_token_length_check"
  end
end
