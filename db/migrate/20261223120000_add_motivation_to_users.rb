# What brings a player to Battle Town (the onboarding question after the prize): one of User::MOTIVATIONS' keys, NULL until answered.
class AddMotivationToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :motivation, :string, limit: 20
  end
end
