# One choice of a PrizeOptionGroup, a frozen value. `coins_delta` is the surcharge the choice adds to the item's own price (0 or more).
PrizeOption = Data.define(:id, :key, :label, :coins_delta, :active, :position) do
  def active? = active == true
end
