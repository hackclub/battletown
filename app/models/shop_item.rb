# One item in the shop, in the database so staff change it at /admin/shop instead of deploying (projects/battletown/specs/contract.md, "Shop
# catalogue"). Everything that READS the catalogue goes through the `Prize` facade, which wraps these rows; write here only
# from the admin controller, ShopItems::Seed and tests.
#
# - `key` names the item in `orders.prize_key` and `users.prize_key` (text, no foreign key): it is set once and never changes,
#   and a row is never deleted, so those stay valid. To take an item off sale, archive it (`active: false`): hidden from the
#   shop, landing and onboarding pick, still valid for people who picked it and for orders already made.
# - The one price is `coins`. Orders copy the price and name when they are made, so changing it never changes a past order.
# - `was_coins` is set only while the item is on sale: the old price, shown struck through next to `coins`. It is for showing only; nothing
#   charges, refunds or compares with it. Higher than `coins`, never on the free signup item (a check constraint too). `bin/rails shop:sale:apply`
#   and `shop:sale:end` set and clear it for a whole price list (Shop::Sale); staff can also set it by hand at /admin/shop.
# - `kind` is `regular` (bought with coins), `free_signup` (the sticker anyone can claim once; at most one exists) or `event` (a prize an event gives
#   for 0 coins, such as the limited sticker of a ship event: never bought, never listed in the Armoury, no options; staff pick one for an event at
#   /admin/ship_event, and replace its picture here like any other).
# - The picture is the re-encoded WebP from ShipImages::Processor (the original upload is never kept). It lives in `image_content` or, when the
#   `r2_storage` flag was on at upload (or a backfill moved it), in the private R2 bucket under `image_storage_key`: the row's own key decides
#   (`image_bytes` reads whichever). List queries leave its bytes out (`without_content`); reading `image_content` on such a row raises
#   MissingAttributeError. `lock_version` makes two
#   admins saving the same item at once a friendly "someone else changed it" instead of a silent overwrite.
class ShopItem < ApplicationRecord
  include ImageStore::Backed
  stores_image_in ImageStore::Slots::SHOP

  KEY_FORMAT = /\A[a-z0-9_]{1,60}\z/
  TIERS = %w[daily weekly shop].freeze
  KINDS = %w[regular free_signup event].freeze
  NAME_MAX = 60
  DESCRIPTION_MAX = 200
  EMOJI_MAX = 8
  COINS_MAX = 1_000_000
  CONTENT_TYPE = "image/webp".freeze

  attr_readonly :key, :kind

  # Colour, size and the like (plans/shop-options.md). Never deleted with the item (items are never deleted); the free sticker has none.
  has_many :option_groups, -> { order(:position, :id) }, class_name: "ShopOptionGroup", dependent: nil, inverse_of: :shop_item
  # What it costs Hack Club per region (staff only; ShopItems::Costs). Never deleted with the item (items are never deleted).
  has_many :costs, -> { order(:region) }, class_name: "ShopItemCost", dependent: nil, inverse_of: :shop_item

  before_validation :normalize_text

  validates :key, format: { with: KEY_FORMAT, message: "can only use lowercase letters, numbers and underscores (up to 60)" },
                  uniqueness: { message: "is already used by another item" }
  validates :name, presence: true, length: { maximum: NAME_MAX }
  validates :description, length: { maximum: DESCRIPTION_MAX }
  validates :emoji, length: { maximum: EMOJI_MAX }, allow_nil: true
  validates :coins, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: COINS_MAX }
  validates :tier, inclusion: { in: TIERS }
  validates :kind, inclusion: { in: KINDS }
  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 100_000 }
  validates :was_coins, numericality: { only_integer: true, less_than_or_equal_to: COINS_MAX }, allow_nil: true
  validate :price_matches_kind
  validate :ships_to_real_countries
  validate :was_coins_above_price
  validate :only_one_free_signup, on: :create

  after_commit { Prize.reload! }

  scope :without_content, -> { select(column_names - [ "image_content" ]) }
  scope :in_order, -> { order(:position, :id) }
  scope :active, -> { where(active: true) }
  scope :archived, -> { where(active: false) }

  def free_signup? = kind == "free_signup"

  def event? = kind == "event"

  # Costs nothing and is never on sale: the free signup sticker and an event prize.
  def coinless? = free_signup? || event?

  # Whether it can be sent to this country (ISO 3166-1 alpha-2): not one of `blocked_countries` (where no allowed store delivers it), and, when
  # the item has an "only sent to" list (`ships_to`, for an item meant for some countries alone), one of those. Both empty: anywhere. Nothing to
  # post (requires_shipping off) goes anywhere.
  def ships_to?(country)
    code = country.to_s.upcase
    !requires_shipping || ((ships_to.blank? || ships_to.include?(code)) && !Array(blocked_countries).include?(code))
  end

  # "US CA GB" from a list, or "" when there is none; and back, from what staff type (spaces or commas, any case). Blank means no list.
  def ships_to_text = Array(ships_to).join(" ")

  def ships_to_text=(text)
    self.ships_to = self.class.country_list(text)
  end

  def blocked_countries_text = Array(blocked_countries).join(" ")

  def blocked_countries_text=(text)
    self.blocked_countries = self.class.country_list(text)
  end

  def self.country_list(text)
    codes = text.to_s.upcase.split(/[\s,]+/).compact_blank.uniq
    codes.empty? ? nil : codes.sort
  end

  # On sale: there is an old price to show struck through, and the sale has not ended (ShopItems::Sale.ends_at).
  def on_sale? = !was_coins.nil? && ShopItems::Sale.live?

  # Whether it has a picture. Safe on a row loaded without its bytes.
  def image? = image_sha256.present?

  # The picture, served by ShopItemImagesController. The version changes whenever the picture does, so the long cache is safe.
  def image_path
    return unless image?

    Rails.application.routes.url_helpers.shop_item_image_path(key, v: image_sha256.first(12))
  end

  # The same picture with its backdrop removed and margins trimmed (ShopItems::Cutout), made on request by the same controller.
  # The landing page uses it so every prize sits on its stone alike.
  def cutout_image_path
    return unless image?

    Rails.application.routes.url_helpers.shop_item_image_path(key, v: image_sha256.first(12), cutout: 1)
  end

  # The bytes of the picture, loaded on their own (from R2 when the item has an object key). Nil when there is none. Raises
  # ImageStore::Unavailable when R2 cannot answer.
  def self.image_content_for(key) = without_content.find_by(key: key.to_s)&.then { |item| item.image? ? item.image_bytes : nil }

  # Stores a picture made by ShipImages::Processor (a ShipImages::Processed). With the flag `r2_storage` on this PUTS the object to R2 first (the one
  # network call; the admin controller makes it before the save transaction), so a failed put raises ImageStore::Error and changes nothing. The item
  # must have been loaded with its picture. The old object, if the item had one, is queued for deletion when the item is saved.
  def attach_image(processed, actor: nil)
    image_slot.attach(self, processed, actor: actor)
    assign_attributes(image_width: processed.width, image_height: processed.height)
  end

  def remove_image
    image_slot.detach(self)
    assign_attributes(image_width: nil, image_height: nil)
  end

  def self.human_attribute_name(attribute, options = {})
    { "was_coins" => "Price before the sale" }.fetch(attribute.to_s) { super }
  end

  private

  def normalize_text
    self.name = name.to_s.squish
    self.description = description.to_s.squish
    self.emoji = emoji.to_s.strip.presence
  end

  def price_matches_kind
    return if coins.nil?

    errors.add(:coins, event? ? "must be 0 for an event prize" : "must be 0 for the free signup item") if coinless? && coins.positive?
    errors.add(:coins, "must be more than 0 (an item that costs nothing can't be bought)") if kind == "regular" && coins.zero?
  end

  def ships_to_real_countries
    { ships_to: ships_to, blocked_countries: blocked_countries }.each do |field, codes|
      unknown = Array(codes).reject { |code| code.match?(/\A[A-Z]{2}\z/) && TZInfo::Country.all_codes.include?(code) }
      errors.add(field, "has codes that are not countries: #{unknown.join(', ')}") if unknown.any?
    end
  end

  # The old price has to be the higher one, or "was" would be a lie.
  def was_coins_above_price
    return if was_coins.nil?

    if coinless?
      errors.add(:was_coins, event? ? "must be empty for an event prize" : "must be empty for the free signup item")
    elsif coins.is_a?(Integer) && was_coins.is_a?(Integer) && was_coins <= coins
      errors.add(:was_coins, "must be more than the price (#{coins} coins), or empty when the item is not on sale")
    end
  end

  def only_one_free_signup
    return unless free_signup? && self.class.where(kind: "free_signup").exists?

    errors.add(:base, "There is already a free signup item: edit that one instead of adding another.")
  end
end
