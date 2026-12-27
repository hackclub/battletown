# The one-time welcome coins for someone who joins from another YSWS (Crescent) are their own ledger kind, `ysws_import`, a credit written once
# per person under the key `ysws_import:<program>:<user id>`. The lists are written out literally so this migration keeps working if the model
# constants change later; they hold every kind present when this was written.
#
# Safe on a live table: the new, wider constraints are added NOT VALID (no table scan under lock) and validated afterwards (which only takes a
# light lock), and only then are the old ones dropped. A pod still running the old code writes only old kinds, which both versions allow.
class AddYswsImportToCoinTransactions < ActiveRecord::Migration[8.1]
  KINDS = %w[ship_approval streak_bonus purchase refund adjustment quest_reward team_bonus ysws_import].freeze
  CREDIT_KINDS = %w[ship_approval streak_bonus refund quest_reward team_bonus ysws_import].freeze
  OLD_KINDS = %w[ship_approval streak_bonus purchase refund adjustment quest_reward team_bonus].freeze
  OLD_CREDIT_KINDS = %w[ship_approval streak_bonus refund quest_reward team_bonus].freeze

  disable_ddl_transaction!

  def up
    add_check_constraint :coin_transactions, "kind IN (#{list(KINDS)})", name: "coin_transactions_kind_v2_check", validate: false
    add_check_constraint :coin_transactions, sign_rule(CREDIT_KINDS), name: "coin_transactions_sign_v2_check", validate: false
    validate_check_constraint :coin_transactions, name: "coin_transactions_kind_v2_check"
    validate_check_constraint :coin_transactions, name: "coin_transactions_sign_v2_check"
    remove_check_constraint :coin_transactions, name: "coin_transactions_kind_check"
    remove_check_constraint :coin_transactions, name: "coin_transactions_sign_check"
  end

  def down
    execute "DELETE FROM coin_transactions WHERE kind = 'ysws_import'"
    add_check_constraint :coin_transactions, "kind IN (#{list(OLD_KINDS)})", name: "coin_transactions_kind_check"
    add_check_constraint :coin_transactions, sign_rule(OLD_CREDIT_KINDS), name: "coin_transactions_sign_check"
    remove_check_constraint :coin_transactions, name: "coin_transactions_kind_v2_check"
    remove_check_constraint :coin_transactions, name: "coin_transactions_sign_v2_check"
  end

  private

  def sign_rule(credit_kinds) = "(kind IN (#{list(credit_kinds)}) AND amount > 0) OR (kind = 'purchase' AND amount < 0) OR kind = 'adjustment'"

  def list(values) = values.map { |value| "'#{value}'" }.join(", ")
end
