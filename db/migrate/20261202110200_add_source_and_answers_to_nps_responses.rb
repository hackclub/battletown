# The survey now asks two optional questions instead of one comment ("What are we doing well?" and "How can we improve?"), and
# records which channel took the answer. Expand-only: nothing is removed or renamed, so the old code keeps working during a deploy.
#
# - `source`: where the answer came from. Every existing row was a Slack link.
# - `doing_well` and `improve`: free text from a teen, so the same rules as `comment` (plain text, at most 300 characters, also
#   checked by the database, shown to staff only, emptied by `bin/rails nps:prune` after `nps.comment_retention_days`).
# - `comment` stays as the legacy column: new code never writes it, the prune still empties it, and it is dropped by a later
#   migration once its text is gone. There is no email column: the address is read from the user when it is needed.
class AddSourceAndAnswersToNpsResponses < ActiveRecord::Migration[8.1]
  def change
    add_column :nps_responses, :source, :string, null: false, default: "slack_dm"
    add_column :nps_responses, :doing_well, :string, limit: 300
    add_column :nps_responses, :improve, :string, limit: 300
    add_check_constraint :nps_responses, "source IN ('slack_dm', 'orpheus', 'strip')", name: "nps_responses_source_check"
    add_check_constraint :nps_responses, "doing_well IS NULL OR char_length(doing_well) <= 300", name: "nps_responses_doing_well_length_check"
    add_check_constraint :nps_responses, "improve IS NULL OR char_length(improve) <= 300", name: "nps_responses_improve_length_check"
    add_index :nps_responses, [ :user_id, :answered_at ]
  end
end
