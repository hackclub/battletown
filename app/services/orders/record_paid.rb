module Orders
  # Staff records what Hack Club actually paid for an order (the card charge: item, tax and shipping), in US dollars as typed: "84.99",
  # "$1,102", "0" for a free replacement, or blank to clear it. Any status but cancelled (a cancelled order was never bought). It changes
  # no status and no coins, tells the buyer nothing, and writes an `order_paid_recorded` audit row, under the same locks as every change to
  # an order. Raises Orders::Invalid for anything that is not a dollar amount.
  class RecordPaid
    def self.call(...) = new(...).call

    def initialize(order:, by:, dollars:)
      @order = order
      @by = by
      @dollars = dollars.to_s
    end

    def call
      raise NotAllowed, "Only an admin can do that." unless @by&.admin?

      cents = parse
      User.find(@order.user_id).with_lock do
        @order.lock!
        raise NotAllowed, "A cancelled order was never bought." if @order.cancelled?
        next Result.new(order: @order, event: nil, outcome: :unchanged) if @order.paid_cents == cents

        before = @order.paid_cents
        @order.update_columns(paid_cents: cents, updated_at: Time.current)
        AdminAudit.record!(actor: @by, action: "order_paid_recorded", subject: @order,
                           metadata: { order_id: @order.id, paid_cents_before: before, paid_cents_after: cents, cost_cents: @order.cost_cents })
        Result.new(order: @order, event: nil, outcome: :done)
      end
    end

    private

    def parse
      clean = @dollars.delete("$, ").strip
      return nil if clean.empty?
      raise Invalid, "What Hack Club paid must be a dollar amount, like 84.99." unless clean.match?(/\A\d{1,5}(\.\d{1,2})?\z/)

      (BigDecimal(clean) * 100).to_i
    end
  end
end
