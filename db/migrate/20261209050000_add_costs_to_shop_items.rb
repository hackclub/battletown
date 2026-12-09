# What shop items cost Hack Club (config/shop_costs.yml): staff-only data, never shown to players.
#
# - shop_item_costs: one row per item and region, the landed cost in US cents (price, checkout tax and shipping), where it was priced and a
#   note. No row means the cost there is not known. Rows are replaced by staff freely (they are prices, not history: an order keeps its own copy).
# - shop_items.ships_to: the countries a posted item can be sent to (ISO 3166-1 alpha-2). NULL means no list yet: it ships anywhere, as before.
# - shop_items.higher_value: the item is priced at the higher dollars-an-hour target. Staff tick it; the blended cost only suggests it.
#
# Expand-only: a new table and two new columns with safe defaults. Old pods ignore all of it.
class AddCostsToShopItems < ActiveRecord::Migration[8.1]
  REGIONS = %w[US CA UK EU AU IN ROW].freeze

  def change
    create_table :shop_item_costs do |t|
      t.references :shop_item, null: false, index: false, foreign_key: { on_delete: :restrict }
      t.string :region, limit: 3, null: false
      t.integer :cost_cents, null: false
      t.string :store, limit: 120, null: false, default: ""
      t.string :note, limit: 200, null: false, default: ""
      t.timestamps
    end
    add_index :shop_item_costs, %i[shop_item_id region], unique: true
    add_check_constraint :shop_item_costs, "region IN (#{REGIONS.map { |region| "'#{region}'" }.join(', ')})", name: "shop_item_costs_region_check"
    add_check_constraint :shop_item_costs, "cost_cents BETWEEN 1 AND 1000000", name: "shop_item_costs_cost_check"

    add_column :shop_items, :ships_to, :string, array: true
    add_check_constraint :shop_items, "ships_to IS NULL OR array_to_string(ships_to, ',') ~ '^([A-Z]{2}(,[A-Z]{2})*)?$'", name: "shop_items_ships_to_check"
    add_column :shop_items, :higher_value, :boolean, null: false, default: false
  end
end
