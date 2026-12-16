# The coins a verified program participant earns for shipping enough approved hours here (Terra's 15 coins at 10 hours) are their own ledger kind,
# `ysws_milestone`, a credit written once per person under the key `ysws_milestone:<program>:<user id>`. The lists are written out literally so this
# migration keeps working if the model constants change later; they hold every kind present when this was written.
#
# Same safe shape as AddYswsImportToCoinTransactions: the new, wider constraints are added NOT VALID, validated, and only then are the old ones dropped.
# The old ones are found by what they are (a check on coin_transactions named coin_transactions_kind* / coin_transactions_sign*), not by one exact name,
# because the earlier migration named its replacements differently from the schema file. A pod still running the old code writes only old kinds,
# which both versions allow.
class AddYswsMilestoneToCoinTransactions < ActiveRecord::Migration[8.1]
  KINDS = %w[ship_approval streak_bonus purchase refund adjustment quest_reward team_bonus ysws_import ysws_milestone].freeze
  CREDIT_KINDS = %w[ship_approval streak_bonus refund quest_reward team_bonus ysws_import ysws_milestone].freeze
  OLD_KINDS = %w[ship_approval streak_bonus purchase refund adjustment quest_reward team_bonus ysws_import].freeze
  OLD_CREDIT_KINDS = %w[ship_approval streak_bonus refund quest_reward team_bonus ysws_import].freeze

  disable_ddl_transaction!

  def up
    old = kind_and_sign_constraints
    add_check_constraint :coin_transactions, "kind IN (#{list(KINDS)})", name: "coin_transactions_kind_v3_check", validate: false
    add_check_constraint :coin_transactions, sign_rule(CREDIT_KINDS), name: "coin_transactions_sign_v3_check", validate: false
    validate_check_constraint :coin_transactions, name: "coin_transactions_kind_v3_check"
    validate_check_constraint :coin_transactions, name: "coin_transactions_sign_v3_check"
    old.each { |name| remove_check_constraint :coin_transactions, name: name }
  end

  def down
    old = kind_and_sign_constraints
    execute "DELETE FROM coin_transactions WHERE kind = 'ysws_milestone'"
    add_check_constraint :coin_transactions, "kind IN (#{list(OLD_KINDS)})", name: "coin_transactions_kind_check"
    add_check_constraint :coin_transactions, sign_rule(OLD_CREDIT_KINDS), name: "coin_transactions_sign_check"
    old.each { |name| remove_check_constraint :coin_transactions, name: name }
  end

  private

  # The kind and sign checks on coin_transactions now (read before this migration adds or removes any).
  def kind_and_sign_constraints
    select_values("SELECT conname FROM pg_constraint WHERE conrelid = 'coin_transactions'::regclass AND contype = 'c' AND (conname LIKE 'coin\\_transactions\\_kind%' OR conname LIKE 'coin\\_transactions\\_sign%')")
  end

  def sign_rule(credit_kinds) = "(kind IN (#{list(credit_kinds)}) AND amount > 0) OR (kind = 'purchase' AND amount < 0) OR kind = 'adjustment'"

  def list(values) = values.map { |value| "'#{value}'" }.join(", ")
end
