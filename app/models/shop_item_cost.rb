# What one shop item costs Hack Club to get to a buyer in one region, in US cents (staff only; config/shop_costs.yml). The landed cost:
# price, the tax or VAT the store charges at checkout and shipping, never the import duty the recipient pays. `store` says where it was
# priced and `note` anything staff should know when buying ("list price, not the holiday sale"). One row per item and region at most.
class ShopItemCost < ApplicationRecord
  STORE_MAX = 120
  NOTE_MAX = 200
  CENTS_MAX = 1_000_000

  belongs_to :shop_item

  before_validation { self.store = store.to_s.squish; self.note = note.to_s.squish }

  validates :region, inclusion: { in: ->(_) { ShopItems::Costs::Config.current.regions } }, uniqueness: { scope: :shop_item_id }
  validates :cost_cents, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: CENTS_MAX }
  validates :store, length: { maximum: STORE_MAX }
  validates :note, length: { maximum: NOTE_MAX }
end
