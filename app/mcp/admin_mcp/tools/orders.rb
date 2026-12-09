module AdminMcp::Tools::Orders
  # The staff orders queue (/admin/orders). No address or tracking number: the order's admin page opens the address through its audited reveal.
  class ListOrders < AdminMcp::Tool
    reads "list_orders", "List orders",
          "Shop orders as the staff queue lists them, waiting ones first: who (display name and user id), the item and its choices, coins, status " \
          "(#{Order::STATUSES.join(', ')}), whether it ships, and the dates. No address or tracking number. q matches words of the item or a choice, or #id. " \
          "Answers { total, orders }.",
          { status: { type: "string", enum: Order::STATUSES },
            kind: { type: "string", enum: Order::KINDS },
            user_id: { type: "integer", description: "Only this person's orders." },
            q: { type: "string", maxLength: 100, description: "Words of the item or a choice, or an order number." },
            **AdminMcp::Tool::PAGE }

    def self.run(args, _caller)
      orders = Order.queue_order.includes(:user, :current_option_selections)
      orders = orders.where(status: args[:status]) if args[:status].presence_in(Order::STATUSES)
      orders = orders.where(kind: args[:kind]) if args[:kind].presence_in(Order::KINDS)
      orders = orders.where(user_id: args[:user_id]) if args[:user_id]
      orders = Orders::Search.call(orders, text(args[:q])) if text(args[:q]).present?
      total, rows = page(orders, args)
      { total: total, orders: rows.map { AdminMcp::Present.order(it) } }
    end
  end

  # The order page's Ship button (Orders::Ship): the order is marked sent and the buyer gets the "shipped" message once.
  class MarkOrderShipped < AdminMcp::Tool
    writes "mark_order_shipped", "Mark an order shipped",
           "Marks a waiting order as shipped, as the order page's Ship button does (Orders::Ship), with optional tracking, and queues the buyer's " \
           "\"shipped\" message (it never carries the tracking number). An order on hold must be released on the page first. A physical order with no " \
           "address on file is refused: ship it from the order page, which takes the override reason. Shipping a shipped order changes nothing.",
           { order_id: { type: "integer", description: "The order id." },
             note: { type: "string", maxLength: 300, description: "A staff note for the order's history." },
             tracking: { type: "object", description: "Optional: { carrier, number, label } (carrier from the order page's list; label only for other).",
                         properties: { carrier: { type: "string" }, number: { type: "string" }, label: { type: "string" } } } },
           required: %w[order_id]

    def self.run(args, caller)
      order = Order.find(args[:order_id])
      tracking = (args[:tracking] || {}).to_h.slice(:carrier, :number, :label, "carrier", "number", "label").to_h { |key, value| [ key.to_s, value.is_a?(String) ? value : "" ] }
      result = Orders::Ship.call(order: order, by: caller.user, as: :staff, reason_code: "", note: text(args[:note], max: 300), tracking: tracking)
      { order_id: order.id, changed: result.changed?, status: order.reload.status, shipped_at: order.shipped_at }
    rescue Shop::Error => error
      raise AdminMcp::Refused, error.message
    end
  end

  # The week's quests (/admin/quests).
  class ListQuests < AdminMcp::Tool
    reads "list_quests", "List quests",
          "Daily quests by date: title, description, the dates it runs, difficulty, reward coins and its goal. from and to (YYYY-MM-DD) pick the days; " \
          "default the 7 days from today. Each also has how many ships attached it and how many of those a reviewer confirmed.",
          { from: { type: "string", description: "First day, YYYY-MM-DD." }, to: { type: "string", description: "Last day, YYYY-MM-DD." } }

    def self.run(args, _caller)
      today = AdminClock.today
      from = date(args[:from]) || today
      to = date(args[:to]) || (from + 6)
      raise AdminMcp::Refused, "Ask for at most 62 days." if to - from > 62

      quests = Quest.daily.without_content.where(starts_on: from..to).chronological.to_a
      attached = ShipQuest.where(quest_id: quests.map(&:id)).group(:quest_id).count
      confirmed = ShipQuest.confirmed.where(quest_id: quests.map(&:id)).group(:quest_id).count
      { from: from, to: to, quests: quests.map { AdminMcp::Present.quest(it).merge(ships_attached: attached.fetch(it.id, 0), confirmed: confirmed.fetch(it.id, 0)) } }
    end

    def self.date(value)
      return nil unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

      Date.iso8601(value)
    rescue Date::Error
      raise AdminMcp::Refused, "#{value} is not a date."
    end
  end
end
