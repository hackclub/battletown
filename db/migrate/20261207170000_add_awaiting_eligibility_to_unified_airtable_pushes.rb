class AddAwaitingEligibilityToUnifiedAirtablePushes < ActiveRecord::Migration[8.1]
  STATUSES = %w[pending pushed failed skipped needs_review awaiting_signin].freeze

  def up
    replace_status_check(STATUSES + %w[awaiting_eligibility])
  end

  def down
    execute "UPDATE unified_airtable_pushes SET status = 'pending', awaiting_since = NULL, last_error_code = NULL WHERE status = 'awaiting_eligibility'"
    replace_status_check(STATUSES)
  end

  private

  def replace_status_check(statuses)
    remove_check_constraint :unified_airtable_pushes, name: "unified_airtable_pushes_status_check"
    list = statuses.map { |status| "'#{status}'" }.join(", ")
    add_check_constraint :unified_airtable_pushes, "status IN (#{list})", name: "unified_airtable_pushes_status_check"
  end
end
