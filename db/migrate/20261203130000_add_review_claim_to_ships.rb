# The review queue's soft lock (Ships::Claim): which staff member has claimed a waiting ship, and when the claim was taken or last renewed, so two reviewers do not review the same
# ship. A claim lapses on its own after Ships::Claim::TTL. Additive only: two nullable columns, no backfill (every existing ship starts unclaimed),
# and an older pod that does not know them keeps working. The staff member is forgotten (nulled) when their account is deleted, like reviewer_id.
class AddReviewClaimToShips < ActiveRecord::Migration[8.1]
  def change
    add_reference :ships, :claimed_by, null: true, foreign_key: { to_table: :users, on_delete: :nullify },
                                       index: { where: "claimed_by_id IS NOT NULL" }
    add_column :ships, :claimed_at, :datetime
  end
end
