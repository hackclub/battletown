# `last_signed_in_at`: when the person last came back through Hack Club Auth (stamped by ApplicationController#sign_in); a Loops event
# (Loops::UserSync). `loops_synced_at`: when their row was last sent to the Loops users table in Airtable. NULL means due now, so a change
# that matters to Loops (a sign-in, a ship, a new active project) just nulls it and the next run picks them up first.
# The index is built concurrently, so it never blocks sign-ins on the users table.
class AddLoopsSyncToUsers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :users, :last_signed_in_at, :datetime, if_not_exists: true
    add_column :users, :loops_synced_at, :datetime, if_not_exists: true
    add_index :users, :loops_synced_at, name: "index_users_on_loops_synced_at", algorithm: :concurrently, if_not_exists: true
  end
end
