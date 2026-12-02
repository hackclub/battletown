module Orders
  # Read-only reconciliation of shop option prices (plans/shop-options.md, 5 and 9.5): `bin/rails shop_items:check_options` prints what it finds.
  # Two invariants hold for every order that Shop::Purchase and Orders::ChangeOptions wrote:
  #   price    orders.coins == base price + the deltas of the order's current choices
  #   ledger   the order's coin ledger rows add up to minus what it holds (-coins) while it is not cancelled or refunded, and to 0 after
  # It never fixes anything: a mismatch is for a person to look at. The sticker is skipped (it is free and has no choices). It names orders by
  # id only, never a person.
  class OptionsCheck
    Problem = Data.define(:order_id, :kind, :expected, :actual)
    Result = Data.define(:checked, :problems) do
      def ok? = problems.empty?
    end

    BATCH = 500
    ENDED = %w[cancelled refunded].freeze

    def self.call = new.call

    def call
      checked = 0
      problems = []
      Order.where(kind: "purchase").in_batches(of: BATCH) do |batch|
        ids = batch.pluck(:id)
        deltas = OrderOptionSelection.current.where(order_id: ids).group(:order_id).sum(:coins_delta)
        ledger = CoinTransaction.where(reference_type: "Order", reference_id: ids).group(:reference_id).sum(:amount)
        batch.each do |order|
          checked += 1
          problems.concat(problems_for(order, deltas.fetch(order.id, 0), ledger.fetch(order.id, 0)))
        end
      end
      Result.new(checked: checked, problems: problems)
    end

    private

    def problems_for(order, deltas, ledger_sum)
      found = []
      price = order.base_price + deltas
      found << Problem.new(order.id, "price", price, order.coins) if order.coins != price
      held = ENDED.include?(order.status) ? 0 : -order.coins
      found << Problem.new(order.id, "ledger", held, ledger_sum) if ledger_sum != held
      found
    end
  end
end
