module Orders
  # Copies what an order is expected to cost Hack Club onto it (staff only; ShopItems::Costs): the cost of its item for the region of its
  # shipping address. With no address (nothing to post) or no cost for that region, the item's blended cost is used and the order is marked
  # estimated, unless every region the item has costs for costs the same (a gift card), which is then exact. An item with no costs at all
  # leaves the order's cost empty, whatever its choices add (a part of a cost is never stored as if it were the whole).
  #
  # The order's current choices add their extra cost (ShopOption#extra_cost_cents, US cents, the same in every region: a dearer version that costs
  # $15 more to buy), read live like the item's own costs. The total is capped at what an order's cost may be (orders_cost_cents_check),
  # so an absurd catalogue never rolls a purchase back.
  #
  # Called by Orders::Place and Shop::ClaimSticker inside the transaction that makes the order (after its address and its choices), by
  # Orders::AttachAddress.replace! when the buyer changes the address while the order waits, and by Orders::ChangeOptions when the choices
  # change. Later changes to the item's or the options' costs never touch an order by themselves, but each of those calls reads them all afresh: a
  # change of choices re-costs the item and every current choice at today's figures, even after staff recorded what they paid (Orders::RecordPaid).
  module CostSnapshot
    CENTS_MAX = ShopItemCost::CENTS_MAX

    module_function

    def call(order)
      item = ShopItem.without_content.find_by(key: order.prize_key)
      costs = item ? item.costs.to_a : []
      country = OrderAddress.where(order_id: order.id).pick(:country) # read fresh: the address may have been saved a moment ago
      order.update_columns(**values(costs, country, item, extra_cents: costs.empty? ? 0 : extra_cents(order)))
      order
    end

    # What the order's current choices add to the item's cost, read now (an option an order used is never deleted, so every row is there).
    def extra_cents(order)
      ids = OrderOptionSelection.current.where(order_id: order.id).pluck(:shop_option_id)
      ids.empty? ? 0 : ShopOption.where(id: ids).sum(:extra_cost_cents)
    end

    def values(costs, country, item, extra_cents: 0)
      empty = { cost_cents: nil, cost_region: nil, cost_estimated: false }
      return empty if costs.empty?

      region = country.present? ? ShopItems::Costs.region_for(country) : nil
      own = costs.find { |cost| cost.region == region }
      return { cost_cents: capped(own.cost_cents + extra_cents), cost_region: region, cost_estimated: false } if own

      blend = ShopItems::Costs.blend(item, costs: costs)
      return empty unless blend

      { cost_cents: capped(blend.cents + extra_cents), cost_region: region, cost_estimated: costs.map(&:cost_cents).uniq.size > 1 }
    end

    def capped(cents) = [ cents, CENTS_MAX ].min
  end
end
