# The sale's settings for a test (config/shop_sale.yml), so none depends on the real date or on that file's end.
module SaleHelper
  DURING_SALE = Time.utc(2026, 12, 20, 12) # before config/shop_sale.yml's `ships_by`

  # A sale with a fixed end, the override the settings still allow.
  def with_sale_ending(ends_at)
    settings = ShopItems::Sale.settings.merge(ends_at: ends_at)
    stub_method(ShopItems::Sale, :settings, -> { settings }) { yield }
  end
end
