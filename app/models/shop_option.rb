# One choice in a shop option group: "Black" in Colour, "M" in Size. It may add coins to the item's price (`coins_delta`, a surcharge:
# 0 or more, never a discount, so the item's own price stays what it is and always positive). The total of an order is the item's price
# plus the deltas of the options chosen.
#
# `key` is set once and never changes. The rest (label, delta, position, active) staff may edit; an order keeps its own snapshot of what
# it chose, so editing here never rewrites an order. An option that any order ever used (even one since cancelled or changed) cannot be
# deleted, only archived: `destroyable?` says so with a friendly message and ON DELETE RESTRICT is the backstop for races.
# No stock: `active` is the only availability control, and an archived option can still be KEPT by an order that already holds it.
#
# Staff-only money, never shown to a player: `extra_cost_cents` is what picking it adds to the item's cost to Hack Club, in US cents, the same in
# every region (Orders::CostSnapshot adds it to an order's expected cost). `was_coins_delta` is set only while the choice is on sale: its
# surcharge before the sale, shown struck through next to `coins_delta`, like ShopItem#was_coins (ShopItems::Sale sets and clears it). It is for
# showing only; orders copy `coins_delta` alone.
#
# The picture (optional) is stored exactly like a shop item's (ImageStore::Slots::OPTION, the re-encoded WebP in `image_content` or in R2) and
# served by ShopOptionImagesController; the shop shows the picked choice's picture, else the item's. Every list of options leaves the bytes out
# (`without_content`, and the group's `options` association does it for you): a row that writes a picture must be loaded whole.
class ShopOption < ApplicationRecord
  include ShopOptionText
  include ImageStore::Backed
  stores_image_in ImageStore::Slots::OPTION

  MAX_PER_GROUP = 20
  EXTRA_COST_CENTS_MAX = 1_000_000
  CONTENT_TYPE = ShopItem::CONTENT_TYPE
  # "15", "15.00", "$1,015.50": whole dollars and at most two places of cents.
  DOLLARS = /\A\d{1,5}(\.\d{1,2})?\z/

  attr_readonly :key, :shop_option_group_id

  belongs_to :group, class_name: "ShopOptionGroup", foreign_key: :shop_option_group_id, inverse_of: :options
  has_many :selections, class_name: "OrderOptionSelection", dependent: nil

  # For `without_content`: counting a relation that selects several columns counts its rows instead.
  module CountsRows
    def count(column_name = nil, &) = block_given? ? super(&) : super(column_name || :all)
  end

  validates :key, uniqueness: { scope: :shop_option_group_id, message: "is already used by another choice in this group" }, if: -> { key.to_s.match?(KEY_FORMAT) }
  validates :coins_delta, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: ShopItem::COINS_MAX }
  validates :active, inclusion: { in: [ true, false ] }
  validates :extra_cost_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: EXTRA_COST_CENTS_MAX }
  validates :was_coins_delta, numericality: { only_integer: true, less_than_or_equal_to: ShopItem::COINS_MAX }, allow_nil: true
  validate :extra_cost_is_dollars
  validate :was_coins_delta_above_surcharge
  validate :label_is_unique_among_active, if: :active?
  validate :group_has_room, on: :create

  before_destroy :ensure_destroyable, prepend: true
  after_commit { Prize.reload! }

  # Every column but the picture's bytes. `count` on it counts rows (a plain count would count the selected columns, which SQL refuses), so the
  # group's `options.count` still works.
  scope :without_content, -> { select(column_names - [ "image_content" ]).extending(CountsRows) }
  scope :in_order, -> { order(:position, :id) }
  scope :active, -> { where(active: true) }
  scope :archived, -> { where(active: false) }

  # The address of a choice's picture (ShopOptionImagesController). The version changes whenever the picture does, so the long cache is safe.
  # `cutout: true` is the same picture with its backdrop removed (ShopItems::Cutout). Built from keys, so the catalogue needs no extra query.
  def self.image_path_for(item_key, group_key, option_key, sha256, cutout: false)
    return if sha256.blank?

    Rails.application.routes.url_helpers.shop_option_image_path(item_key, group_key, option_key, v: sha256.first(12), cutout: (1 if cutout))
  end

  def destroyable? = !OrderOptionSelection.exists?(shop_option_id: id)

  # How many orders ever picked this option (any revision).
  def used_count = OrderOptionSelection.where(shop_option_id: id).distinct.count(:order_id)

  # Whether it has a picture. Safe on a row loaded without its bytes.
  def image? = image_sha256.present?

  # On sale: there is an old surcharge to show struck through, and the sale has not ended (ShopItems::Sale.ends_at).
  def on_sale? = !was_coins_delta.nil? && ShopItems::Sale.live?

  # The extra cost in dollars for the staff form ("15.00", "0.00"); what staff typed when it was not a dollar amount, so the form shows it back.
  def extra_cost_usd
    return @extra_cost_typed if @extra_cost_typed
    return if extra_cost_cents.nil?

    format("%.2f", extra_cost_cents / 100.0)
  end

  # From the staff form: "15", "15.00" or "$1,015.50" in US dollars. Anything else (a blank field too: 0 is how staff say "none") is kept as
  # typed and refused by the validation, so a mistyped cost never quietly becomes another number.
  def extra_cost_usd=(text)
    clean = text.to_s.delete("$, ").strip
    if clean.match?(DOLLARS)
      @extra_cost_typed = nil
      self.extra_cost_cents = (BigDecimal(clean) * 100).to_i
    else
      @extra_cost_typed = text.to_s
    end
  end

  # Stores a picture made by ShipImages::Processor, like ShopItem#attach_image: with the flag `r2_storage` on this PUTS the object to R2 first (the
  # admin controller calls it before the save transaction). The row must have been loaded with its picture (not `without_content`).
  def attach_image(processed, actor: nil)
    image_slot.attach(self, processed, actor: actor)
    assign_attributes(image_width: processed.width, image_height: processed.height)
  end

  def remove_image
    image_slot.detach(self)
    assign_attributes(image_width: nil, image_height: nil)
  end

  def self.human_attribute_name(attribute, options = {})
    { "extra_cost_cents" => "Extra cost", "extra_cost_usd" => "Extra cost", "was_coins_delta" => "Extra coins before the sale" }.fetch(attribute.to_s) { super }
  end

  private

  def extra_cost_is_dollars
    errors.add(:extra_cost_usd, "must be a dollar amount, like 15.00 (0 for none)") if @extra_cost_typed
  end

  # The old surcharge has to be the higher one, or "was" would be a lie.
  def was_coins_delta_above_surcharge
    return unless coins_delta.is_a?(Integer) && was_coins_delta.is_a?(Integer) && was_coins_delta <= coins_delta

    errors.add(:was_coins_delta, "must be more than the extra coins (#{coins_delta}), or empty when the choice is not on sale")
  end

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
