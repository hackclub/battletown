module Orders
  # Copies what an order is expected to cost Hack Club onto it (staff only; ShopItems::Costs): the cost of its item for the region of its
  # shipping address. With no address (nothing to post) or no cost for that region, the item's blended cost is used and the order is marked
  # estimated, unless every region the item has costs for costs the same (a gift card), which is then exact. An item with no costs at all
  # leaves the order's cost empty.
  #
  # Called by Orders::Place and Shop::ClaimSticker inside the transaction that makes the order (after its address), and by
  # Orders::AttachAddress.replace! when the buyer changes the address while the order waits: the cost follows the address until staff buy it.
  # Later changes to the item's costs never touch an order.
  module CostSnapshot
    module_function

    def call(order)
      item = ShopItem.without_content.find_by(key: order.prize_key)
      costs = item ? item.costs.to_a : []
      country = OrderAddress.where(order_id: order.id).pick(:country) # read fresh: the address may have been saved a moment ago
      order.update_columns(**values(costs, country, item))
      order
    end

    def values(costs, country, item)
      empty = { cost_cents: nil, cost_region: nil, cost_estimated: false }
      return empty if costs.empty?

      region = country.present? ? ShopItems::Costs.region_for(country) : nil
      own = costs.find { |cost| cost.region == region }
      return { cost_cents: own.cost_cents, cost_region: region, cost_estimated: false } if own

      blend = ShopItems::Costs.blend(item, costs: costs)
      return empty unless blend

      { cost_cents: blend.cents, cost_region: region, cost_estimated: costs.map(&:cost_cents).uniq.size > 1 }
    end
  end
end
