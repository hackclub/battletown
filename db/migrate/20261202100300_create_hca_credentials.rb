# The Hack Club Auth access token a player signed in with, kept so the checkout can read their saved shipping addresses without
# sending them through Hack Club Auth a second time (projects/battletown/plans/address-flow.md, section 3). It is the sign-in
# token, so it carries every sign-in scope (name, email, address, verification): the rules are strict. ACCESS TOKEN ONLY, no refresh
# token is stored (so there is no way to renew it silently), encrypted at rest by the model, never used past 30 days after it was
# captured, deleted on sign-out, on a 401 and with the person (ON DELETE CASCADE, so the data-deletion API removes it too). The
# lengths are written out literally so this migration keeps working if the model changes later.
class CreateHcaCredentials < ActiveRecord::Migration[8.1]
  def change
    create_table :hca_credentials do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.text :access_token, null: false
      t.string :scopes, null: false, default: ""
      t.datetime :expires_at, null: false
      t.datetime :connected_at, null: false
      t.datetime :last_used_at
      t.boolean :needs_reauth, null: false, default: false
      t.timestamps
    end

    add_check_constraint :hca_credentials, "char_length(scopes) <= 300", name: "hca_credentials_scopes_length_check"
    # Ciphertext is JSON with a header, so it is longer than the token; this only stops runaway values.
    add_check_constraint :hca_credentials, "char_length(access_token) <= 4000", name: "hca_credentials_access_token_length_check"
  end
end
