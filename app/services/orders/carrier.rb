module Orders
  # One entry of `carriers` in config/orders.yml. Its own file, so Zeitwerk can autoload `Orders::Carrier` without `Orders::Config` having been loaded first.
  Carrier = Data.define(:key, :name, :url)
end
