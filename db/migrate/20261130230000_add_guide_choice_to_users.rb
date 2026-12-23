# What a new coder chose on the dashboard's first card: "guide" (follow a beginner guide) or "own" (start on their own). Blank until they choose.
class AddGuideChoiceToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :guide_choice, :string
    add_check_constraint :users, "guide_choice IS NULL OR guide_choice IN ('guide', 'own')", name: "users_guide_choice_check"
  end
end
