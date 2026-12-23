# A reviewer now has two ways to send a ship back (Ships::RequestChanges and Ships::Reject): "changes needed" (the notes are to-dos for the next ship, the
# hours are free again) and "rejected" (the project cannot be shipped again, the hours stay spent). Existing `rejected` rows stay `rejected`.
# This widens the checks that mention `rejected` to the new status `changes_needed`, adds the to-do list (`review_todos`, one text per to-do, only on
# a changes-needed ship) and the notification kind `ship_changes_needed`. The check lists are written out literally, like the earlier kind migrations.
class SplitShipRejectionFromChangesNeeded < ActiveRecord::Migration[8.1]
  OLD_KINDS = %w[daily_reminder link_question ship_reminder ship_mvp ship_approved ship_rejected returning_nudge nps_prompt
                 order_shipped order_fulfilled order_cancelled order_refunded crew_join_request].freeze
  NEW_KINDS = (OLD_KINDS + %w[ship_changes_needed]).freeze
  KIND_CHECKS = { notifications: "notifications_kind_check", notification_preferences: "notification_preferences_kind_check" }.freeze

  def up
    add_column :ships, :review_todos, :jsonb, null: false, default: []
    add_check_constraint :ships, "jsonb_typeof(review_todos) = 'array'", name: "ships_review_todos_check"
    replace_ship_checks(%w[draft submitted approved rejected changes_needed withdrawn], %w[rejected changes_needed], %w[submitted approved rejected changes_needed])
    replace_kind_checks(NEW_KINDS)
  end

  def down
    execute "UPDATE ships SET status = 'rejected' WHERE status = 'changes_needed'"
    replace_ship_checks(%w[draft submitted approved rejected withdrawn], %w[rejected], %w[submitted approved rejected])
    execute "DELETE FROM notifications WHERE kind = 'ship_changes_needed'"
    execute "DELETE FROM notification_preferences WHERE kind = 'ship_changes_needed'"
    replace_kind_checks(OLD_KINDS)
    remove_check_constraint :ships, name: "ships_review_todos_check"
    remove_column :ships, :review_todos
  end

  private

  def list(values) = values.map { |value| "'#{value}'" }.join(", ")

  def replace_ship_checks(statuses, sent_back, with_answer)
    { "ships_status_check" => "status IN (#{list(statuses)})",
      "ships_reviewed_at_check" => "status NOT IN (#{list(%w[approved] + sent_back)}) OR reviewed_at IS NOT NULL",
      "ships_rejection_reason_presence_check" => "(status IN (#{list(sent_back)})) = (rejection_reason IS NOT NULL)",
      "ships_hours_spent_rejected_check" => "NOT hours_spent OR status IN (#{list(sent_back)})",
      "ships_made_it_own_required_check" => "tutorial_based IS NOT TRUE OR status NOT IN (#{list(with_answer)}) OR made_it_own IS NOT NULL AND char_length(btrim(made_it_own)) >= 1" }.each do |name, expression|
      remove_check_constraint :ships, name: name
      add_check_constraint :ships, expression, name: name
    end
  end

  def replace_kind_checks(kinds)
    KIND_CHECKS.each do |table, name|
      remove_check_constraint table, name: name
      add_check_constraint table, "kind IN (#{list(kinds)})", name: name
    end
  end
end
