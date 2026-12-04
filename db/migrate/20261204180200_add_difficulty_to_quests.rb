# Each daily quest has a difficulty (easy, medium or hard) that sets its bonus (config quests.difficulties). Existing rows, including the
# retired weekly ones, become "medium", which is what every quest paid before there were tiers. The allowed names live in config, not here.
class AddDifficultyToQuests < ActiveRecord::Migration[8.1]
  def change
    add_column :quests, :difficulty, :string, null: false, default: "medium"
  end
end
