class AddReviewDraftToShips < ActiveRecord::Migration[8.1]
  def change
    # The reviewer's unsent work on the review page (checklist answers, outcome, message, technical features), saved as they go. Cleared on a decision.
    add_column :ships, :review_draft, :jsonb, null: false, default: {}
    add_column :ships, :review_draft_updated_at, :datetime
    # A plain id, no foreign key: a deleted reviewer just shows as "Another reviewer".
    add_column :ships, :review_draft_updated_by_id, :bigint
    # What staff typed to lift a hard approval blocker, by blocker key (Ships::ApprovalBlockers). Kept with the approval.
    add_column :ships, :approval_overrides, :jsonb, null: false, default: {}
  end
end
