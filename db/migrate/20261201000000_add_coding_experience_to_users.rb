# The "Have you coded a project before?" answer (never, little, few, lots), kept on the account so the dashboard's guide pop-up still
# knows a new coder on another device. Before this it lived only in the session.
class AddCodingExperienceToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :coding_experience, :string
    add_check_constraint :users, "coding_experience IS NULL OR coding_experience IN ('never', 'little', 'few', 'lots')", name: "users_coding_experience_check"
  end
end
