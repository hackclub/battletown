# The three things a player ticks on the ship form that no check can know: the screenshots show the project running, the README says how to run it,
# and the playable link has all of the changes. Kept on the ship (a draft is saved as it is filled in), a hash of "shots" / "readme" / "playable" => true.
class AddConfirmationsToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :confirmations, :jsonb, default: {}, null: false
  end
end
