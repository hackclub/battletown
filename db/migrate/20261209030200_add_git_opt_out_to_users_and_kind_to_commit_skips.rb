# "I don't use GitHub" in the commit pop-up: the player stays in the manual commit mode (a git link and an "I've committed" button) until they connect
# GitHub, which clears it. An "I've committed" press is a commit_skips row too (it restarts the project's uncommitted-time clock the same way), told
# apart from a "Skip for now" by its kind.
class AddGitOptOutToUsersAndKindToCommitSkips < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :github_opt_out_at, :datetime
    add_column :commit_skips, :kind, :string, null: false, default: "skip"
    add_check_constraint :commit_skips, "kind IN ('skip', 'committed')", name: "commit_skips_kind_check"
  end
end
