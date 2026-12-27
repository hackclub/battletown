# Shop item options, part 2 of 3: what an order chose, kept as the order's own snapshot, and the two columns that make a change after
# ordering safe.
#
# order_option_selections: one row per (order, group, revision). The labels, keys and price delta are COPIED here when the choice is made, so
# renaming, re-pricing or archiving an option later never rewrites an order. The current picks of an order are the rows whose
# `superseded_at_revision` is NULL; a change after ordering writes new rows for the groups that changed and stamps the rows they replace
# (the only update a row ever gets). Rows are never deleted by the app; the database removes them with the order (and so with the person).
# Both foreign keys into the catalogue are RESTRICT, so an option or group that any order ever used can only be archived, never deleted, and
# the composite key makes "this option in that group" a database fact.
#
# orders.base_coins: the item's own price when the order was made (NULL for orders placed before options: then it is `coins`). A later
# change adds option deltas to THIS, so a later change of the item's price never re-prices an old order.
# orders.options_revision: how many times the choices were changed after ordering (0 = never). The compare-and-set value of a change.
# orders_kind_coins_check is left alone: a purchase total is base plus deltas, so it is always more than 0, and a sticker has no options.
#
# Expand-only (a new table, a nullable column and one with a default): old pods keep inserting orders without either.
class CreateOrderOptionSelectionsAndOrderColumns < ActiveRecord::Migration[8.1]
  def change
    add_column :orders, :base_coins, :integer
    add_column :orders, :options_revision, :integer, null: false, default: 0
    add_check_constraint :orders, "base_coins IS NULL OR (base_coins > 0 AND base_coins <= coins)", name: "orders_base_coins_check"
    add_check_constraint :orders, "options_revision >= 0", name: "orders_options_revision_check"

    create_table :order_option_selections do |t|
      t.references :order, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :shop_option_group, null: false, index: false, foreign_key: { on_delete: :restrict }
      t.bigint :shop_option_id, null: false
      t.string :group_key, limit: 40, null: false
      t.string :option_key, limit: 40, null: false
      t.string :group_label, limit: 40, null: false
      t.string :option_label, limit: 40, null: false
      t.integer :group_position, null: false, default: 0
      t.integer :coins_delta, null: false
      t.integer :revision, null: false, default: 0
      t.integer :superseded_at_revision
      t.datetime :created_at, null: false
    end
    add_foreign_key :order_option_selections, :shop_options, column: %i[shop_option_id shop_option_group_id],
                                                             primary_key: %i[id shop_option_group_id], on_delete: :restrict
    add_index :order_option_selections, %i[order_id shop_option_group_id revision], unique: true, name: "index_order_option_selections_on_order_group_revision"
    # At most one CURRENT pick per group per order: the database forbids two options of one group on one order.
    add_index :order_option_selections, %i[order_id shop_option_group_id], unique: true, where: "superseded_at_revision IS NULL",
                                                                           name: "index_order_option_selections_one_current_per_group"
    add_index :order_option_selections, :shop_option_id
    add_index :order_option_selections, :shop_option_id, where: "superseded_at_revision IS NULL", name: "index_order_option_selections_current_option"
    add_index :order_option_selections, :shop_option_group_id
    add_check_constraint :order_option_selections, "group_key ~ '^[a-z0-9_]{1,40}$' AND option_key ~ '^[a-z0-9_]{1,40}$'", name: "order_option_selections_key_check"
    add_check_constraint :order_option_selections,
                         "char_length(btrim(group_label)) BETWEEN 1 AND 40 AND group_label !~ '[[:cntrl:]]' AND " \
                         "char_length(btrim(option_label)) BETWEEN 1 AND 40 AND option_label !~ '[[:cntrl:]]'",
                         name: "order_option_selections_label_check"
    add_check_constraint :order_option_selections, "coins_delta >= 0", name: "order_option_selections_coins_delta_check"
    add_check_constraint :order_option_selections, "group_position BETWEEN 0 AND 100000", name: "order_option_selections_group_position_check"
    add_check_constraint :order_option_selections, "revision >= 0", name: "order_option_selections_revision_check"
    add_check_constraint :order_option_selections, "superseded_at_revision IS NULL OR superseded_at_revision > revision",
                         name: "order_option_selections_superseded_check"
  end
end
