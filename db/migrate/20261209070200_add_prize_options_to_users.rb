# The choices a player's goal holds (the owner, 2026-12-09): with prize_key "steam_gift_card_25", prize_options {"amount": "usd_100"} aims at the
# $100 card, and the goal's price, hours and picture follow base + the chosen surcharges. A flat { group key => option key } map in the same
# shape as a purchase's `options[...]` (Shop::Options.parse), by the keys that never change, so no foreign key: a pick whose option is archived
# or gone simply stops matching and the goal falls back to the base price for that group. The model logic (validation, reading) comes with the
# goal picker; this only adds the column.
#
# The database keeps it a small object, and empty whenever there is no goal. (A CHECK cannot count the keys of a jsonb object; the model allows
# at most six groups, and the byte bound holds six 40-character keys with room to spare.)
#
# Expand-only: a column with a safe default. Old pods ignore it.
class AddPrizeOptionsToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :prize_options, :jsonb, null: false, default: {}
    add_check_constraint :users, "jsonb_typeof(prize_options) = 'object'", name: "users_prize_options_object_check"
    add_check_constraint :users, "octet_length(prize_options::text) <= 600", name: "users_prize_options_size_check"
    add_check_constraint :users, "prize_key IS NOT NULL OR prize_options = '{}'::jsonb", name: "users_prize_options_goal_check"
  end
end
