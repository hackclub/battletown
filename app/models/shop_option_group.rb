# A group of choices on one shop item: "Colour", "Size". Staff build them at /admin/shop/:key/options (plans/shop-options.md).
#
# - A group belongs to one REGULAR item. The free signup sticker has none: `shop_item_kind` is held to 'regular' by a check and a
#   composite foreign key to the item's own (id, kind), so even raw SQL cannot attach one.
# - The player picks at most one option per group (a radio or a select). `required` makes picking one compulsory when buying.
# - It is OFFERED to a player only when it is active and has at least one active option, so an emptied required group never makes an
#   item unbuyable.
# - `key` is set once and never changes (orders keep their own copy of it). A group no order ever used can be deleted; once any order
#   used it (even an order since changed or cancelled) it can only be archived (`active: false`): the database refuses the delete
#   (ON DELETE RESTRICT from order_option_selections), `destroyable?` says so first with a friendly message.
# - Labels may be renamed freely: an order stores its own snapshot of the label, so history never changes.
# - There is no stock. `active` is the only availability control.
class ShopOptionGroup < ApplicationRecord
  include ShopOptionText

  MAX_PER_ITEM = 6

  attr_readonly :key, :shop_item_id, :shop_item_kind

  belongs_to :shop_item
  # Without the picture bytes: the catalogue, the purchase's locks and the admin page all list options, and none of them shows a picture's bytes.
  # Destroying a group destroys each option through its model, so a picture in R2 is queued for deletion (ImageStore::Backed).
  has_many :options, -> { without_content.order(:position, :id) }, class_name: "ShopOption", dependent: :destroy, inverse_of: :group
  has_many :selections, class_name: "OrderOptionSelection", dependent: nil

  validates :key, uniqueness: { scope: :shop_item_id, message: "is already used by another group of this item" }, if: -> { key.to_s.match?(KEY_FORMAT) }
  validates :required, :active, inclusion: { in: [ true, false ] }
  validate :item_is_a_regular_item
  validate :label_is_unique_among_active, if: :active?
  validate :item_has_room, on: :create

  # The destroy check runs before the options are destroyed (prepend), so a group that was used loses nothing.
  before_destroy :ensure_destroyable, prepend: true
  after_commit { Prize.reload! }

  scope :in_order, -> { order(:position, :id) }
  scope :active, -> { where(active: true) }
  scope :archived, -> { where(active: false) }

  # Never used by any order, so a delete cannot lose history. (The foreign keys are the backstop for an order placed a moment later.)
  def destroyable? = !OrderOptionSelection.exists?(shop_option_group_id: id)

  # How many orders ever picked from this group (any revision), for "used by N orders".
  def used_count = OrderOptionSelection.where(shop_option_group_id: id).distinct.count(:order_id)

  # Offered to players: active, and at least one active option.
  def offered? = active? && options.any?(&:active?)

  private

  def item_is_a_regular_item
    return if shop_item.nil? || shop_item.kind == "regular"

    errors.add(:base, "The free sticker has no options.")
  end

  def label_is_unique_among_active
    return if label.blank? || label.match?(CONTROL) # the control-character check says so; a NUL byte would not even reach the database

    others = self.class.where(shop_item_id: shop_item_id, active: true).where("lower(label) = lower(?)", label)
    others = others.where.not(id: id) if persisted?
    errors.add(:label, "is already used by another group of this item") if others.exists?
  end

  def item_has_room
    return if shop_item_id.nil?

    errors.add(:base, "An item can have at most #{MAX_PER_ITEM} groups. Archive one you don't need, or reuse it.") if self.class.where(shop_item_id: shop_item_id).count >= MAX_PER_ITEM
  end

  def ensure_destroyable
    return if destroyable?

    errors.add(:base, "Orders used this group, so it can't be deleted. Archive it instead.")
    throw :abort
  end
end
