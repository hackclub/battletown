# "How did you find Battletown?" in the person's own words (Armand, 2026-11-30: a required text box, not a list).
# referral_source stays for referral links, which are counted by slug.
class AddHeardAboutToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :heard_about, :string, limit: 500
  end
end
