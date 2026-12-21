# One choice of a PrizeOptionGroup, a frozen value. `coins_delta` is the surcharge the choice adds to the item's own price (0 or more).
#
# `image` and `cutout_image` are the choice's own picture (paths to ShopOptionImagesController), nil when it has none: the shop shows the picked
# choice's picture, else the item's. `was_coins_delta` is its surcharge before the sale (nil when it is not on sale; see `on_sale?`).
# What a choice adds to the item's cost to Hack Club (ShopOption#extra_cost_cents) is staff only and deliberately not here: this copy is what the
# player's pages render from, so a later `to_h` into a page can never carry it. Staff pages and Orders::CostSnapshot read ShopOption itself.
PrizeOption = Data.define(:id, :key, :label, :coins_delta, :active, :position, :image, :cutout_image, :was_coins_delta) do
  def initialize(id:, key:, label:, coins_delta:, active:, position:, image: nil, cutout_image: nil, was_coins_delta: nil)
    super
  end

  def active? = active == true

  def image? = !image.nil?

  # On sale: an old surcharge to show struck through, while the sale lasts (ShopItems::Sale.ends_at), like Prize#on_sale? for the item's price.
  def on_sale? = !was_coins_delta.nil? && ShopItems::Sale.live?
end
