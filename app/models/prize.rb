# The shop catalogue as the rest of the app reads it: a thin, read-only facade over the `shop_items` table (ShopItem), which
# staff edit at /admin/shop. Callers never touch ShopItem; they use this, and its public API is the one the app always had.
#
#   Prize.all          every item, ARCHIVED ones too, in the order staff set (position)
#   Prize.paid         what a person can pick or buy: active, regular items only, so neither the free sticker nor an event's prize (landing, onboarding picker, shop grid)
#   Prize.active       active items, the free sticker included
#   Prize.free_signup  the free signup sticker when it is on offer (active), else nil
#   Prize.event_prizes the active prizes of kind `event` (what a ship event can give; never in the shop)
#   Prize.find(key)    one item by key, archived or not (nil when unknown): orders and users keep working for archived items
#   Prize.keys         EVERY key, archived included: the allowlist for stored `users.prize_key` / `orders.prize_key`
#
# The one price is `coins`; `hours` is derived from it (coins / Game::Config coins_per_hour) for the landing page and
# onboarding, which talk in hours. `image` is a same-origin path to the uploaded picture (or an asset name from the YAML
# fallback), nil when there is none. `cutout_image` is the same picture without its backdrop (the landing page uses it), nil when
# there is no uploaded picture. `blocked_countries` is where a posted item can't be sent and `ships_to` the optional "only sent to" list (ShopItem#ships_to?).
#
# Options (colour, size and the like, plans/shop-options.md) are NOT members: `option_groups` and friends read them lazily from the same
# catalogue, for rendering only, and `coins` stays the BASE price everywhere (landing, the onboarding picker, the shop grid). A player's goal
# with the choices it aims at is a Goal (User#goal), which the dashboard, the pace slider and the Change goal pop-up read instead. What a
# purchase costs is decided from fresh rows by Shop::Options::Resolver, never from this copy.
#
# A sale (`was_coins`, nil when the item is not on sale) is the old price, for showing only: struck through next to `coins` with a "Sale" tag
# (shop/_item_tag, shop/_sale_price). `coins` is still the price everywhere, `hours` included; `was_hours_text` is the old price in hours for the
# pages that talk in hours. Nothing charges, refunds or compares with it.
#
# The catalogue is read once per request (ShopItems::Catalogue) so a page adds one query however many times it asks, and
# it is dropped whenever an item changes. While the table is missing (boot, assets:precompile, before the migration) or
# empty (a fresh database nobody seeded), it falls back to config/prizes.yml, the default seed.
Prize = Data.define(:key, :name, :description, :coins, :emoji, :image, :tier, :free_signup, :active, :position, :requires_shipping, :cutout_image,
                    :ships_to, :was_coins, :blocked_countries, :kind) do
  def initialize(active: true, position: 0, requires_shipping: true, cutout_image: nil, ships_to: nil, was_coins: nil, blocked_countries: nil, kind: nil, **attributes) =
    super(active: active, position: position, requires_shipping: requires_shipping, cutout_image: cutout_image, ships_to: ships_to, was_coins: was_coins,
          blocked_countries: blocked_countries, kind: kind || (attributes[:free_signup] ? "free_signup" : "regular"), **attributes)

  def self.all = ShopItems::Catalogue.items

  def self.active = all.select(&:active?)

  # What a person can pick or buy: regular items only (the free sticker and an event's prize are claimed, never bought or picked).
  def self.paid = active.select(&:regular?)

  # The prizes an event can give (kind `event`), active ones.
  def self.event_prizes = active.select(&:event?)

  def self.free_signup = active.find(&:free_signup?)

  def self.keys = all.map(&:key)

  def self.find(key) = all.find { |prize| prize.key == key.to_s }

  # Drops the per-request copy; the next call reads the table again.
  def self.reload! = ShopItems::Catalogue.reset

  def free_signup? = free_signup == true

  # `regular` (bought with coins), `free_signup` or `event` (ShopItem).
  def regular? = kind == "regular"

  def event? = kind == "event"

  # The picture to show for it (the cut-out when there is one), or nil. An event prize with no picture is shown as the question-mark sticker (shared/_event_sticker_art).
  def art = cutout_image.presence || image.presence

  # Still on offer (not archived).
  def active? = active == true

  # Posted to the buyer, so ordering it asks for a delivery address (staff clear this for an item with nothing to post).
  def requires_shipping? = requires_shipping != false

  # Whether it can be sent to this country (ISO 3166-1 alpha-2): not a blocked country, and one of the "only sent to" countries when the item has
  # that list. The same rule as ShopItem#ships_to?. A nil country (none chosen yet) is never refused here: the order checks the real address.
  def ships_to?(country)
    return true if !requires_shipping? || country.nil?

    code = country.to_s.upcase
    (ships_to.blank? || ships_to.include?(code)) && !Array(blocked_countries).include?(code)
  end

  # Hours of approved coding `coins` cost before any bonus: a whole number, or one decimal place (rounded half up).
  def self.hours_for(coins)
    tenths = (coins * 10r / Game::Config.current.coins_per_hour).round
    (tenths % 10).zero? ? tenths / 10 : tenths / 10.0
  end

  # "2 hours", "1 hour", "1.5 hours".
  def self.hours_text_for(coins)
    value = hours_for(coins)
    "#{value} #{value == 1 ? 'hour' : 'hours'}"
  end

  def hours = self.class.hours_for(coins)

  # Every option group of this item, archived ones too, in staff order, each with all its options (PrizeOptionGroup). Empty while the
  # `shop_options` flag is off, for an item that came from the YAML fallback, and for the free sticker.
  def option_groups = ShopItems::Catalogue.option_groups_for(key)

  # What a player is offered: active groups with at least one active option, each holding only its active options.
  def active_option_groups
    option_groups.select(&:offered?).map { |group| group.with(options: group.active_options) }.freeze
  end

  def options? = active_option_groups.any?

  # Some offered choice costs extra, so the base price is only a "from" price.
  def price_varies? = active_option_groups.any? { |group| group.options.any? { |option| option.coins_delta.positive? } }

  def hours_text = self.class.hours_text_for(coins)

  # On sale: an old price, higher than `coins`, to show struck through (the database guarantees it is higher), until the sale ends
  # (ShopItems::Sale.ends_at). After that the old price is just not shown; `coins` stays what the sale made it.
  def on_sale? = !was_coins.nil? && was_coins > coins && ShopItems::Sale.live?

  # The old price in hours ("4 hours"), nil when the item is not on sale.
  def was_hours_text = (self.class.hours_text_for(was_coins) if on_sale?)
end
