# Shop item options, part 1 of 3 (projects/battletown/plans/shop-options.md): the catalogue side. A group (Colour, Size) belongs to one
# regular item; an option (Black, M) belongs to one group and may add coins to the item's price (a surcharge, never a discount).
#
# Staff edit these at /admin/shop/:key/options. Nothing is ever deleted once an order has used it (order_option_selections, the next
# migration, references both with ON DELETE RESTRICT): archive with `active` instead. Keys are set once and never change (attr_readonly on
# the models, not a trigger: db/schema.rb would lose a trigger on `db:schema:load`).
#
# The free signup sticker has no options. That is a database fact, not a rule someone has to remember: the group carries the item's kind in
# a column that must be 'regular' and a composite foreign key ties it to the item's own (id, kind), so a group can only point at a regular
# item and the item's kind can never drift (kind is attr_readonly).
#
# Expand-only: new tables and one new unique index. Old pods ignore all of it.
class CreateShopOptionGroupsAndOptions < ActiveRecord::Migration[8.1]
  KEY_CHECK = "key ~ '^[a-z0-9_]{1,40}$'".freeze
  LABEL_CHECK = "char_length(btrim(label)) BETWEEN 1 AND 40 AND label !~ '[[:cntrl:]]'".freeze

  def change
    # The target of the composite foreign key below (a foreign key needs a unique index over exactly the referenced columns).
    add_index :shop_items, %i[id kind], unique: true, name: "index_shop_items_on_id_and_kind"

    create_table :shop_option_groups do |t|
      t.bigint :shop_item_id, null: false
      t.string :shop_item_kind, null: false, default: "regular"
      t.string :key, limit: 40, null: false
      t.string :label, limit: 40, null: false
      t.integer :position, null: false, default: 0
      t.boolean :required, null: false, default: false
      t.boolean :active, null: false, default: true
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_index :shop_option_groups, %i[shop_item_id key], unique: true
    add_index :shop_option_groups, %i[shop_item_id active position], name: "index_shop_option_groups_on_item_active_position"
    add_index :shop_option_groups, "shop_item_id, lower(label)", unique: true, where: "active", name: "index_shop_option_groups_active_label"
    add_check_constraint :shop_option_groups, "shop_item_kind = 'regular'", name: "shop_option_groups_regular_item_check"
    add_check_constraint :shop_option_groups, KEY_CHECK, name: "shop_option_groups_key_check"
    add_check_constraint :shop_option_groups, LABEL_CHECK, name: "shop_option_groups_label_check"
    add_check_constraint :shop_option_groups, "position BETWEEN 0 AND 100000", name: "shop_option_groups_position_check"
    add_foreign_key :shop_option_groups, :shop_items, column: %i[shop_item_id shop_item_kind], primary_key: %i[id kind], on_delete: :restrict

    create_table :shop_options do |t|
      t.references :shop_option_group, null: false, index: false, foreign_key: { on_delete: :restrict }
      t.string :key, limit: 40, null: false
      t.string :label, limit: 40, null: false
      t.integer :coins_delta, null: false, default: 0
      t.integer :position, null: false, default: 0
      t.boolean :active, null: false, default: true
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_index :shop_options, %i[shop_option_group_id key], unique: true
    add_index :shop_options, %i[shop_option_group_id active position], name: "index_shop_options_on_group_active_position"
    add_index :shop_options, "shop_option_group_id, lower(label)", unique: true, where: "active", name: "index_shop_options_active_label"
    # The target of order_option_selections' composite foreign key: an order can never name an option together with a group it is not in.
    add_index :shop_options, %i[id shop_option_group_id], unique: true, name: "index_shop_options_on_id_and_shop_option_group_id"
    add_check_constraint :shop_options, KEY_CHECK, name: "shop_options_key_check"
    add_check_constraint :shop_options, LABEL_CHECK, name: "shop_options_label_check"
    add_check_constraint :shop_options, "position BETWEEN 0 AND 100000", name: "shop_options_position_check"
    # A surcharge, never a discount (the item's own price stays positive). 1000000 is ShopItem::COINS_MAX.
    add_check_constraint :shop_options, "coins_delta BETWEEN 0 AND 1000000", name: "shop_options_coins_delta_check"
  end
end
