# Shop item options, part 3 of 3: the order history learns "options_changed". One event per settled change after ordering, carrying the
# order's new `options_revision` (so staff can join it to the selection rows of that revision) and the signed number of coins settled
# through the ledger (plus on a surcharge, minus on a refund of the difference). Ids and numbers only: no label, no note content.
#
# The action allowlist is replaced by a strict superset (the current list plus the new action), added NOT VALID, validated, and swapped in
# under the old name, so a pod still running the previous release is not affected: every action it writes is still allowed.
class ExpandOrderEventsForOptions < ActiveRecord::Migration[8.1]
  OLD_ACTIONS = %w[held released shipped fulfilled cancelled refunded tracking_updated note_added address_changed address_revealed address_purged].freeze
  NEW_ACTIONS = (OLD_ACTIONS + %w[options_changed]).freeze

  def up
    add_column :order_events, :options_revision, :integer
    add_column :order_events, :coins_change, :integer
    add_check_constraint :order_events, "(action = 'options_changed') = (options_revision IS NOT NULL)", name: "order_events_options_revision_check"
    add_check_constraint :order_events, "options_revision IS NULL OR options_revision >= 1", name: "order_events_options_revision_positive_check"
    add_check_constraint :order_events, "coins_change IS NULL OR action = 'options_changed'", name: "order_events_coins_change_check"
    swap_action_check(NEW_ACTIONS)
  end

  def down
    execute "DELETE FROM order_events WHERE action = 'options_changed'"
    swap_action_check(OLD_ACTIONS)
    remove_check_constraint :order_events, name: "order_events_coins_change_check"
    remove_check_constraint :order_events, name: "order_events_options_revision_positive_check"
    remove_check_constraint :order_events, name: "order_events_options_revision_check"
    remove_column :order_events, :coins_change
    remove_column :order_events, :options_revision
  end

  private

  def swap_action_check(actions)
    add_check_constraint :order_events, "action IN (#{actions.map { |action| "'#{action}'" }.join(', ')})", name: "order_events_action_check_next", validate: false
    validate_check_constraint :order_events, name: "order_events_action_check_next"
    remove_check_constraint :order_events, name: "order_events_action_check"
    execute "ALTER TABLE order_events RENAME CONSTRAINT order_events_action_check_next TO order_events_action_check"
  end
end
