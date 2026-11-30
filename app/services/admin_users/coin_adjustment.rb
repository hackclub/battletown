module AdminUsers
  # Add or take off coins as a new `adjustment` entry in the coin ledger (Coins::Ledger, the only writer). The earlier entries
  # are never edited. No limit per adjustment (staff are trusted and every one is audited); only a balance below zero is refused, and the
  # ledger's integer column sets a technical ceiling (MAX_COINS).
  class CoinAdjustment < Adjustment
    # The ledger's `amount` is a 4-byte integer (2,147,483,647): this stays under it, so one entry can never overflow the column.
    MAX_COINS = 2_000_000_000

    attribute :coins, :string

    validate :coins_are_usable
    validate :balance_stays_positive

    def whole_coins = coins.to_s.match?(/\A\d{1,10}\z/) ? coins.to_i : nil

    def amount = (whole_coins || 0) * sign

    def balance_before = @balance_before ||= Coins::Balance.total(user)

    def balance_after = balance_before + amount

    private

    def existing_record = CoinTransaction.find_by(user_id: user.id, idempotency_key: idempotency_key)

    def write!
      options = { user: user, amount: whole_coins, kind: "adjustment", idempotency_key: idempotency_key, note: reason, created_by: created_by }
      transaction = add? ? Coins::Ledger.credit(**options) : Coins::Ledger.debit(**options)
      AdminAudit.record!(actor: staff, action: "coins_adjusted", subject: user,
                         metadata: { amount: amount, reason: reason, transaction_id: transaction.id, balance_after: Coins::Balance.total(user) })
      transaction
    rescue Coins::InsufficientBalance
      errors.add(:coins, "would take the balance below zero")
      raise Invalid, self
    end

    def coins_are_usable
      return if whole_coins&.between?(1, MAX_COINS)

      errors.add(:coins, "must be a whole number of 1 or more")
    end

    def balance_stays_positive
      return if whole_coins.nil? || !DIRECTIONS.include?(direction)

      errors.add(:coins, "would take the balance below zero (it is #{balance_before} now)") if balance_after.negative?
    end
  end
end
