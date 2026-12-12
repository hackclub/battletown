# The person's first and last name from Hack Club Auth (the `given_name` and `family_name` claims of the `profile` scope, read at every sign-in in
# User#apply_hca_claims). Until now only the one display name was kept. The Loops sync sends them as the contact's name (Loops::UserSync).
# People who have not signed in since this shipped have none yet: the sync falls back to their display name for them.
class AddNamesToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :first_name, :string, limit: 100
    add_column :users, :last_name, :string, limit: 100
  end
end
