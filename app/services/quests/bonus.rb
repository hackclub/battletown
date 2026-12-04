module Quests
  # Pays the quest bonus of ONE approved ship: each quest the reviewer confirmed adds its difficulty's percent (easy 15, medium 30, hard 45) to the ship's
  # coins, at most `max_per_ship` (3) of them (one of each tier is +90%). Called by Ships::Approve inside the approval's own transaction, after the ship's base and
  # streak coins are written, and does nothing while the Flipper flag `quests` is off for that player. A rejected ship never gets here.
  #
  # ADDITIVE stacking: coins = base x (1 + streak + crew + quests). The streak bonus (Coins::ShipPayout) and the crew bonus (Teams::Bonus) are
  # each a percent of the BASE coins and are their own ledger rows; this is a third such row per quest, a percent of the base coins of the first
  # `bonus_hours_cap` (5) approved hours. None of them is a percent of another, so they add and never multiply.
  #
  # Which hours: the quest bonus covers only the first `bonus_hours_cap` approved hours of the ship, so it scales with real shipped time (a
  # 1-hour ship earns a fifth of what a 5-hour one does, a 10-hour ship no more than a 5-hour one) and cannot be farmed. Deflation (coins.
  # deflation_after_hours, 8 coins an hour past 6 hours since the previous ship) is applied to those hours exactly as ShipPayout applies it,
  # counting from the ship's start: Ships::Approve always starts that count at 0, and the cap (5) is below the threshold (6), so the covered
  # hours are always at the full 10 coins an hour and "before deflation" and "after deflation" are the same number. If the two are ever
  # tuned so the cap passes the threshold, the covered hours past it are paid at the deflated rate, the same as the base coins they are a percent of.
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

    # Whole coins one confirmed quest adds to a ship of `approved_seconds`: the base coins of the first `bonus_hours_cap` hours times the quest percent,
    # worked out exactly and rounded once (Coins::Conversion), a half rounding up.
    def coins_per_quest(approved_seconds, difficulty, config: Config.current, game_config: Game::Config.current)
      covered = [ Integer(approved_seconds), config.bonus_seconds_cap ].min
      return 0 unless covered.positive?

      full = covered.clamp(0, game_config.deflation_after_seconds)
      units = Coins::Conversion.units(full_seconds: full, deflated_seconds: covered - full, config: game_config)
      Coins::Conversion.round_units_to_coins(units * config.bonus_bps(difficulty), scale: 10_000)
    end

    # The whole bonus of confirmed quests of these difficulties (what the pages preview): the sum of each one's amount, the best
    # `max_per_ship` of them.
    def total_coins(approved_seconds, difficulties, config: Config.current, game_config: Game::Config.current)
      Array(difficulties).map { |difficulty| coins_per_quest(approved_seconds, difficulty, config: config, game_config: game_config) }
                         .sort.reverse.first(config.max_per_ship).sum
    end

    # The quest percent a player would get on a ship right now: the quests attached to their best open ship (a draft or waiting ship), each at
    # its difficulty's percent, at most max_per_ship of them. 0 while the `quests` flag is off for them. For the dashboard's earning line.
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
        paid = rows.first(config.max_per_ship).filter_map do |row|
          amount = coins_per_quest(ship.approved_seconds, row.quest.difficulty, config: config, game_config: game_config)
          confirm(ship, row, amount, now) if amount.positive?
        end
        Result.new(paid: paid, coins: paid.sum { |row| row.coin_transaction.amount })
      end
    end

    def confirm(ship, row, amount, now)
      entry = Coins::Ledger.credit(user: ship.user, amount: amount, kind: "quest_reward", reference: ship,
                                   idempotency_key: "quest:#{row.quest_id}:ship:#{ship.id}", note: "Quest: #{row.quest.title}".truncate(120), created_by: "quests")
      row.update!(confirmed_at: now, coin_transaction: entry)
      Analytics::Product.quest_confirmed(row)
      row
    end
    private_class_method :confirm
  end
end
