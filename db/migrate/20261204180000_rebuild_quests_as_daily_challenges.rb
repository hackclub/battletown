# Quests become free-text daily challenges that a reviewer confirms (see Quests::Bonus). The old weekly, automatically checked
# quests are KEPT, never deleted: they are marked `legacy` (so no screen or scope offers them any more), their goal and
# reward columns become optional, and the unique week index goes (several quests share a day now). quest_completions is not touched:
# what it already paid stays paid, and nothing reads it any more, so nothing can pay twice.
class RebuildQuestsAsDailyChallenges < ActiveRecord::Migration[8.1]
  GOAL_KEYS = %w[code_days streak_days ship_project link_hackatime add_project].freeze

  def up
    add_column :quests, :title, :string, limit: 80
    add_column :quests, :description, :text
    add_column :quests, :legacy, :boolean, null: false, default: false
    add_column :quests, :image_content, :binary
    add_column :quests, :image_width, :integer
    add_column :quests, :image_height, :integer
    add_column :quests, :image_sha256, :string, limit: 64

    execute "UPDATE quests SET legacy = TRUE, title = 'Weekly quest (retired)'"

    change_column_null :quests, :goal_key, true
    change_column_null :quests, :reward_coins, true
    remove_check_constraint :quests, name: "quests_goal_key_check"
    remove_check_constraint :quests, name: "quests_reward_coins_check"
    add_check_constraint :quests, "goal_key IS NULL OR goal_key IN (#{GOAL_KEYS.map { |key| connection.quote(key) }.join(', ')})", name: "quests_goal_key_check"
    add_check_constraint :quests, "reward_coins IS NULL OR (reward_coins >= 1 AND reward_coins <= 1000)", name: "quests_reward_coins_check"
    add_check_constraint :quests, "legacy OR (char_length(btrim(title)) BETWEEN 1 AND 80 AND char_length(btrim(description)) >= 1)", name: "quests_daily_text_check"
    add_check_constraint :quests, "image_content IS NULL OR (image_sha256 IS NOT NULL AND image_width > 0 AND image_height > 0)", name: "quests_image_check"

    remove_index :quests, :starts_on
    add_index :quests, :starts_on
  end

  # Daily quests cannot exist in the old shape (no goal, no reward), so rolling back removes them (and, by cascade, what was attached to them).
  def down
    execute "DELETE FROM quests WHERE NOT legacy"
    remove_index :quests, :starts_on
    add_index :quests, :starts_on, unique: true
    remove_check_constraint :quests, name: "quests_image_check"
    remove_check_constraint :quests, name: "quests_daily_text_check"
    remove_check_constraint :quests, name: "quests_reward_coins_check"
    remove_check_constraint :quests, name: "quests_goal_key_check"
    change_column_null :quests, :reward_coins, false
    change_column_null :quests, :goal_key, false
    add_check_constraint :quests, "reward_coins >= 1 AND reward_coins <= 1000", name: "quests_reward_coins_check"
    add_check_constraint :quests, "goal_key IN (#{GOAL_KEYS.map { |key| connection.quote(key) }.join(', ')})", name: "quests_goal_key_check"
    remove_column :quests, :image_sha256
    remove_column :quests, :image_height
    remove_column :quests, :image_width
    remove_column :quests, :image_content
    remove_column :quests, :legacy
    remove_column :quests, :description
    remove_column :quests, :title
  end
end
