# Where an NPS entry was answered from: the analytics visit (the sitting, with its referral and utm tags) the answering request belonged to.
# Nullable: Slack DM answers and every entry from before this column have none (/admin/nps shows a labelled guess for those, never stored).
# The visit is deleted with the person's own analytics trail or by an exclusion purge; the answer stays (ON DELETE SET NULL).
class AddAnalyticsVisitToNpsResponses < ActiveRecord::Migration[8.1]
  def change
    add_reference :nps_responses, :analytics_visit, null: true, index: true, foreign_key: { to_table: :analytics_visits, on_delete: :nullify }
  end
end
