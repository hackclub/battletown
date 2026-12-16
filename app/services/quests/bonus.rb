module Quests
  # Pays the quest bonus of ONE approved ship: each quest the reviewer confirmed adds its difficulty's percent (easy 5, medium 10, hard 15) to the ship's
  # coins, at most ONE of each difficulty and `max_per_ship` (3) in all (one of each tier is +30%). Called by Ships::Approve inside the approval's own
  # transaction, after the ship's base and streak coins are written, and does nothing while the Flipper flag `quests` is off for that player. A rejected
  # ship never gets here.
  #
  # One per tier: Quests::Attach never lets a ship carry two quests of one difficulty, but a ship attached before that rule (or a row written some other
  # way) could. Here only the first (oldest row) of each difficulty counts, and the tiers are taken biggest first; the others stay unconfirmed. So the
  # quests can never add more than Quests::Config#max_percent, the figure Game::BonusCap checks against coins.max_total_bonus_percent.
  #
  # ADDITIVE stacking: coins = base x (1 + streak + crew + quests). The streak bonus (Coins::ShipPayout) and the team bonus (Teams::Bonus) are
  # each a percent of the BASE coins and are their own ledger rows; this is a third such row per quest, a percent of the base coins of the first
  # `bonus_hours_cap` (5) approved hours. None of them is a percent of another, so they add and never multiply.
  #
  # Which hours: the quest bonus covers only the first `bonus_hours_cap` approved hours of the ship, so it scales with real shipped time (a
  # 1-hour ship earns a fifth of what a 5-hour one does, a 10-hour ship no more than a 5-hour one) and cannot be farmed. The coin gradient
  # (coins.deflation_start_hours and on) is applied to those hours exactly as ShipPayout applies it, through the same
  # Coins::Conversion.units_between, counting from the ship's start (Ships::Approve always starts that count at 0). The cap (5) is at the start of
  # a normal ship's fall (5), so its covered hours are all at the full rate; a project's first ship starts its fall at 10. If the cap is ever tuned
  # past the start, the covered hours past it are paid at the falling rate, the same as the base coins they are a percent of. (Hours coded before
  # the gradient's cutoff, Game::Config#deflation_from, are never deflated; the covered hours are at the full rate anyway, so nothing changes here.)
  #
  # Rounding: each quest's exact share is worked out in units (Coins::Conversion) and the quest rows are floored as one running total, biggest tier first
  # (Coins::Conversion.floor_with_carry): together they pay floor(the exact quest bonus), never more, and never more than one coin less.
  #
  # Idempotent three ways that agree: the ledger key is `quest:<quest id>:ship:<ship id>` (a repeat returns the row already written), a
  # ship_quests row that is already confirmed is skipped, and the database allows one confirmed row per (player, quest). A quest a player
  # already had confirmed on another ship is skipped (it counts once per person); a quest that would pay 0 coins is left unconfirmed so
  # it is not used up for nothing.
  module Bonus
    Result = Data.define(:paid, :coins) do
      def self.none = new(paid: [], coins: 0)
    end

    module_function

    # The exact bonus one confirmed quest adds to a ship of `approved_seconds`, in coin units x 10_000 (Coins::Conversion): the base of the first
    # `bonus_hours_cap` hours (with the deflation gradient, Coins::Conversion.units_between) times the quest's basis points.
    def units_per_quest(approved_seconds, difficulty, first_ship: false, config: Config.current, game_config: Game::Config.current)
      covered = [ Integer(approved_seconds), config.bonus_seconds_cap ].min
      return 0 unless covered.positive?

      Coins::Conversion.units_between(0, covered, first_ship: first_ship, config: game_config) * config.bonus_bps(difficulty)
    end

    # Whole coins one confirmed quest adds on its own, rounded down (a row can get one more from the running total, see above).
    def coins_per_quest(approved_seconds, difficulty, first_ship: false, config: Config.current, game_config: Game::Config.current)
      Coins::Conversion.floor_units_to_coins(units_per_quest(approved_seconds, difficulty, first_ship: first_ship, config: config, game_config: game_config), scale: 10_000)
    end

    # The whole bonus of confirmed quests of these difficulties (what the pages preview): one per tier, the best `max_per_ship` of them,
    # floored as one total, which is what the payout gives.
    def total_coins(approved_seconds, difficulties, first_ship: false, config: Config.current, game_config: Game::Config.current)
      tiers = counted_tiers(Array(difficulties).map(&:to_s), config)
      units = tiers.sum { |tier| units_per_quest(approved_seconds, tier, first_ship: first_ship, config: config, game_config: game_config) }
      Coins::Conversion.floor_units_to_coins(units, scale: 10_000)
    end

    # The difficulties that count, biggest percent first: each tier once, at most `max_per_ship`.
    def counted_tiers(difficulties, config = Config.current)
      difficulties.uniq.sort_by { |tier| -config.percent(tier) }.first(config.max_per_ship)
    end

    # The quest percent a player would get on a ship right now: the quests attached to their best open ship (a draft or waiting ship), each at
    # its difficulty's percent, one per tier and at most max_per_ship of them. 0 while the `quests` flag is off for them. For the dashboard's earning line.
    def percent_for(user, now: Time.current, config: Config.current)
      return 0 unless Features.enabled?(:quests, user)

      Board.for(user, now: now, config: config).pending_percent
    end

    # `confirmed_quest_ids` are the reviewer's ticks; only quests attached to this ship count. Returns a Result.
    def call(ship:, confirmed_quest_ids:, now: Time.current, config: Config.current, game_config: Game::Config.current)
      return Result.none unless Features.enabled?(:quests, ship.user)

      ticked = Array(confirmed_quest_ids).map { |id| Integer(id, exception: false) }.compact.uniq
      return Result.none if ticked.empty?

      ship.user.with_lock do
        counted_before = ShipQuest.confirmed.where(user_id: ship.user_id).where.not(ship_id: ship.id).pluck(:quest_id)
        rows = ShipQuest.where(ship_id: ship.id, quest_id: ticked).unconfirmed.includes(:quest).order(:id).reject { |row| counted_before.include?(row.quest_id) }
        # Tiers this ship already had paid (a repeated call) count against the one per tier and the cap, too.
        done = ShipQuest.confirmed.where(ship_id: ship.id).joins(:quest).pluck("quests.difficulty")
        first_of_tier = rows.reject { |row| done.include?(row.quest.difficulty) }.group_by { |row| row.quest.difficulty }.transform_values(&:first)
        first_ship = ship.first_on_project?
        carry = 0
        paid = counted_tiers(first_of_tier.keys, config).first([ config.max_per_ship - done.size, 0 ].max).filter_map do |tier|
          row = first_of_tier.fetch(tier)
          units = units_per_quest(ship.approved_seconds, tier, first_ship: first_ship, config: config, game_config: game_config)
          amount, left = Coins::Conversion.floor_with_carry(units, carry: carry, scale: 10_000)
          next unless amount.positive? # paying 0 would use the quest up for nothing; its share is not carried either

          carry = left
          [ confirm(ship, row, amount, now), amount ]
        end
        Result.new(paid: paid.map(&:first), coins: paid.sum(&:last))
      end
    end

    def confirm(ship, row, amount, now)
      # Held while the ship's boss is alive (Coins::Hold, flag `coin_hold`): the quest is used up now, and its ledger row (linked here) is written when the boss ends.
      entry = Coins::Hold.credit(user: ship.user, amount: amount, kind: "quest_reward", ship: ship, ship_quest: row,
                                 idempotency_key: "quest:#{row.quest_id}:ship:#{ship.id}", note: "Quest: #{row.quest.title}".truncate(120), created_by: "quests")
      row.update!(confirmed_at: now, coin_transaction: (entry if entry.is_a?(CoinTransaction)))
      Analytics::Product.quest_confirmed(row)
      row
    end
    private_class_method :confirm
  end
end
