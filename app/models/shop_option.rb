# One choice in a shop option group: "Black" in Colour, "M" in Size. It may add coins to the item's price (`coins_delta`, a surcharge:
# 0 or more, never a discount, so the item's own price stays what it is and always positive). The total of an order is the item's price
# plus the deltas of the options chosen.
#
# `key` is set once and never changes. The rest (label, delta, position, active) staff may edit; an order keeps its own snapshot of what
# it chose, so editing here never rewrites an order. An option that any order ever used (even one since cancelled or changed) cannot be
# deleted, only archived: `destroyable?` says so with a friendly message and ON DELETE RESTRICT is the backstop for races.
# No stock: `active` is the only availability control, and an archived option can still be KEPT by an order that already holds it.
class ShopOption < ApplicationRecord
  include ShopOptionText

  MAX_PER_GROUP = 20

  attr_readonly :key, :shop_option_group_id

  belongs_to :group, class_name: "ShopOptionGroup", foreign_key: :shop_option_group_id, inverse_of: :options
  has_many :selections, class_name: "OrderOptionSelection", dependent: nil

  validates :key, uniqueness: { scope: :shop_option_group_id, message: "is already used by another choice in this group" }, if: -> { key.to_s.match?(KEY_FORMAT) }
  validates :coins_delta, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: ShopItem::COINS_MAX }
  validates :active, inclusion: { in: [ true, false ] }
  validate :label_is_unique_among_active, if: :active?
  validate :group_has_room, on: :create

  before_destroy :ensure_destroyable, prepend: true
  after_commit { Prize.reload! }

  scope :in_order, -> { order(:position, :id) }
  scope :active, -> { where(active: true) }
  scope :archived, -> { where(active: false) }

  def destroyable? = !OrderOptionSelection.exists?(shop_option_id: id)

  # How many orders ever picked this option (any revision).
  def used_count = OrderOptionSelection.where(shop_option_id: id).distinct.count(:order_id)

  private

  def label_is_unique_among_active
    return if label.blank? || label.match?(CONTROL) # the control-character check says so; a NUL byte would not even reach the database

    others = self.class.where(shop_option_group_id: shop_option_group_id, active: true).where("lower(label) = lower(?)", label)
    others = others.where.not(id: id) if persisted?
    errors.add(:label, "is already used by another choice in this group") if others.exists?
  end

  def group_has_room
    return if shop_option_group_id.nil?

    errors.add(:base, "A group can have at most #{MAX_PER_GROUP} choices. Archive one you don't need.") if self.class.where(shop_option_group_id: shop_option_group_id).count >= MAX_PER_GROUP
  end

  def ensure_destroyable
    return if destroyable?

    errors.add(:base, "Orders used this choice, so it can't be deleted. Archive it instead.")
    throw :abort
  end
end
