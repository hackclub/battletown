module ShopItems
  # What the shop is actually costing Hack Club per approved hour (staff only; the figure the sale's $4 an hour aims at): what every order
  # that still stands (not cancelled, not refunded) cost, over every approved hour of shipped work. An order counts at what Hack Club paid
  # for it when staff entered that (Orders::RecordPaid), else at its expected cost (Orders::CostSnapshot). For the orders that have both,
  # what was paid is set against what was expected, so the estimates can be checked. And the coins players hold and have not spent, valued
  # at the orders' own average dollars a coin, as a rough figure for what is still to come.
  #
  # Counts the same people as the rest of the admin numbers (User.analytics_included: no staff, simulated players or testers). Orders with
  # neither figure are counted apart (`uncosted`), never as $0. Aggregates only, no names.
  module Spend
    Region = Data.define(:region, :orders, :cents, :estimated)
    Summary = Data.define(:orders, :cents, :uncosted, :estimated, :paid_orders, :paid_cents, :expected_for_paid_cents, :approved_seconds,
                          :purchase_cents, :coins_spent, :coins_held, :regions) do
      # US cents per approved hour, nil before any approved hour.
      def cents_per_hour = approved_seconds.positive? ? (cents * 3600 * 2 + approved_seconds).div(approved_seconds * 2) : nil

      # US cents a coin is worth on average in the orders so far (purchases only: a free sticker costs coins nothing), nil before any.
      def cents_per_coin = coins_spent.positive? ? Rational(purchase_cents, coins_spent) : nil

      # The coins held now, at that average: roughly what they will cost when spent. Nil before any purchase.
      def held_cents = cents_per_coin && (coins_held * cents_per_coin).round
    end

    STANDING = %w[requested on_hold shipped fulfilled].freeze
    COST = "coalesce(paid_cents, cost_cents)".freeze

    module_function

    def call
      people = User.analytics_included.select(:id)
      orders = Order.where(user_id: people, status: STANDING)
      costed = orders.where("paid_cents IS NOT NULL OR cost_cents IS NOT NULL")
      regions = costed.group(:cost_region).pluck(:cost_region, Arel.sql("count(*)"), Arel.sql("sum(#{COST})"), Arel.sql("count(*) FILTER (WHERE cost_estimated AND paid_cents IS NULL)"))
      purchases = costed.where(kind: "purchase").pluck(Arel.sql("coalesce(sum(#{COST}), 0)"), Arel.sql("coalesce(sum(coins), 0)")).first
      paid = orders.where.not(paid_cents: nil).where.not(cost_cents: nil).pick(Arel.sql("count(*)"), Arel.sql("coalesce(sum(paid_cents), 0)"), Arel.sql("coalesce(sum(cost_cents), 0)"))
      Summary.new(
        orders: regions.sum { |row| row[1] }, cents: regions.sum { |row| row[2] }, uncosted: orders.count - regions.sum { |row| row[1] },
        estimated: regions.sum { |row| row[3] },
        paid_orders: paid[0], paid_cents: paid[1], expected_for_paid_cents: paid[2],
        approved_seconds: Ship.where(user_id: people, status: "approved").sum(:approved_seconds),
        purchase_cents: purchases.first, coins_spent: purchases.last, coins_held: [ CoinTransaction.where(user_id: people).sum(:amount), 0 ].max,
        regions: ShopItems::Costs::Config.current.regions.filter_map do |region|
          row = regions.find { |name, *| name == region }
          row && Region.new(region: region, orders: row[1], cents: row[2], estimated: row[3])
        end + regions.select { |name, *| name.nil? }.map { |row| Region.new(region: nil, orders: row[1], cents: row[2], estimated: row[3]) }
      )
    end
  end
end
