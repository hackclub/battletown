module Dms
  # The prize and coin facts the ported DMs put in their copy, worked out the way the dashboard's prize bar does (Dashboard::Presenter's prize panel): the
  # progress is the coin balance (coins only arrive when a ship is approved) against the price of the prize the player picked. Every line here is always a
  # real sentence, with or without a prize, so a message that uses one always renders for every eligible player (a player who cannot be given the copy would
  # fall out of the treatment group but stay in the holdout, which would bias the A/B test).
  module Progress
    module_function

    # The prize the player picked when it is a paid one (a price in coins), else nil. The free signup sticker and a player with no pick have none.
    def paid_prize(user)
      prize = user.prize_key.present? ? Prize.find(user.prize_key) : nil
      prize if prize && !prize.free_signup? && prize.coins.to_i.positive?
    end

    def balance(user) = Coins::Balance.total(user)

    # Coins held for the boss (Coins::Hold; none with the flag off).
    def held_total(user) = Coins::Hold.summary(user).total

    # With the `coin_hold` flag on, an approved ship's coins wait for the boss: ", and its boss is defeated" (empty with the flag off, so the old sentence is unchanged).
    def coin_hold_clause(user) = Coins::Hold.enabled?(user) ? " and its boss is defeated" : ""

    def coins_text(amount) = Words.count(amount, "coin")

    # "150 of 400 coins": the unit once, after the price (never "150 coins of 400 coins").
    def coins_of_text(coins, price) = "#{ActiveSupport::NumberHelper.number_to_delimited(coins)} of #{coins_text(price)}"

    # One sentence on where the player stands. Never says unshipped time is coins: coins come from approved ships only.
    def line(user)
      prize = paid_prize(user)
      return "Ship what you've built and, once it's approved#{coin_hold_clause(user)}, it turns into coins." unless prize

      coins = balance(user)
      held = held_total(user)
      if coins.zero? && held.positive?
        "Your #{coins_text(held)} arrive when the boss is defeated, toward your *#{prize.name}*."
      elsif coins >= prize.coins
        "You have enough coins for your *#{prize.name}*! Spend them in the armoury."
      elsif coins.positive?
        "You have #{coins_of_text(coins, prize.coins)} toward your *#{prize.name}*."
      else
        "Ship what you've built and, once it's approved#{coin_hold_clause(user)}, it turns into coins toward your *#{prize.name}*."
      end
    end

    # " toward your *Prize*" for a paid prize, otherwise "" (it ends a sentence about coins).
    def prize_tail(user)
      prize = paid_prize(user)
      prize ? " toward your *#{prize.name}*" : ""
    end
  end
end
