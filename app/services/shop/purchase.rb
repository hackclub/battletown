module Shop
  # Buys one paid item with coins: one order and one coin-ledger debit, written together or not at all, under the
  # user's row lock (so two simultaneous buys cannot both spend the same coins). Idempotent on the idempotency key:
  # repeating a call returns the order already made and charges nothing more.
  #
  #   order = Shop::Purchase.call(user: user, prize_key: "tshirt", idempotency_key: key)
  #
  # Choices (colour, size: plans/shop-options.md): `options` is the parsed { group key => option key } the buyer picked. They are resolved strictly
  # under the lock (Shop::Options::Resolver: nothing unknown, archived or missing-but-required is dropped), the order is one unit charged once at the
  # item's price plus the deltas of the options (`coins` is that total, `base_coins` the item's own price), and the order keeps its own copy of what
  # was chosen (OrderOptionSelection, revision 0). `expected_coins` is that TOTAL.
  #
  # Raises Shop::UnknownPrize, ItemUnavailable (archived by staff), FreeItem, PriceChanged (the total differs from `expected_coins`), NotVerified, NotEligible, NeedsRecheck (the last two only while the
  # `eligibility_gate` flag is on), InsufficientCoins, KeyConflict or a Shop::OptionsError (all friendly Shop::Error).
  class Purchase
    def self.call(...) = new(...).call

    # The key the free signup sticker is stored under; a purchase may not use it (it would block that person's sticker for good).
    RESERVED_KEYS = %w[signup_sticker].freeze
    # A key that starts like this is an event sticker claim (ShipEvents::Claim): a purchase may not use one, or it would take that claim's one slot per person.
    RESERVED_PREFIX = "event_sticker:".freeze

    # `expected_coins` is the price the buyer was shown (the confirm form sends it back); when given, a different current price
    # is refused with PriceChanged instead of charging it.
    def initialize(user:, prize_key:, idempotency_key:, expected_coins: nil, options: {})
      @user = user
      @expected_coins = expected_coins
      @options = options
      @prize_key = prize_key.to_s
      @key = idempotency_key.to_s
    end

    def call
      raise KeyConflict unless @key.present? && @key.length <= Order::KEY_MAX && RESERVED_KEYS.exclude?(@key) && !@key.start_with?(RESERVED_PREFIX)

      picks = Options.parse(@options)
      @user.with_lock do
        existing = Order.find_by(user_id: @user.id, idempotency_key: @key)
        next replay(existing, picks) if existing

        Prize.reload! # the price and the archived flag are read again now that the lock is held (the request may have loaded them earlier)
        prize = Prize.find(@prize_key) or raise UnknownPrize
        raise ItemUnavailable unless prize.active?
        raise FreeItem if prize.free_signup? || prize.event? || prize.coins.zero?
        choices = Options::Resolver.call(item_key: prize.key, picks: picks)
        total = choices.total_for(prize.coins)
        raise PriceChanged if @expected_coins && @expected_coins != total
        Spendable.check!(@user)
        raise InsufficientCoins if Spendable.balance(@user) < total

        order = Order.create!(user: @user, prize_key: prize.key, prize_name: prize.name, coins: total, base_coins: prize.coins, kind: "purchase",
                              idempotency_key: @key)
        remember(order, choices)
        Coins::Ledger.debit(user: @user, amount: total, kind: "purchase", reference: order,
                            idempotency_key: "shop:purchase:#{@key}", created_by: "shop")
        Analytics::Product.order_placed(order)
        order
      end
    end

    private

    # The same request again. It must also be the same CHOICES as originally ordered (compared as sent, not re-resolved, so a replay after an
    # option was renamed or archived, or after the choices were changed, still finds its order).
    def replay(order, picks)
      raise KeyConflict unless order.kind == "purchase" && order.prize_key == @prize_key && order.original_signature == signature(picks)

      order
    end

    def signature(picks) = picks.reject { |_, option| option.empty? }.to_a.sort

    # The order's own copy of what it chose. The options were locked by the Resolver, so a delete cannot slip in; a foreign key that still fails
    # means the catalogue moved under the request.
    def remember(order, choices)
      choices.lines.each { |line| line.selection_for(order, 0).save! }
    rescue ActiveRecord::InvalidForeignKey
      raise OptionsChanged
    end
  end
end
