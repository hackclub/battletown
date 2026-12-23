module YswsImport
  # The one-time welcome coins for joining from another YSWS. Written through the coin ledger under the key `ysws_import:<program>:<user id>`, which
  # is idempotent: whoever calls this again (a double submit, a second tab) gets the same row back and nothing is credited twice.
  module Bonus
    module_function

    # The ledger row, or nil when the person did not pick a project from this program (no bonus without it).
    # `any: true` is for an existing player who imports their ships without picking one (YswsImport::Offer): the same key, so never twice.
    def credit!(user, program, any: false)
      ships = user.imported_ships.for_program(program.key)
      ship = ships.picked.first || (ships.order(:id).first if any)
      return unless ship && program.bonus_coins.positive?

      Coins::Ledger.credit(user: user, amount: program.bonus_coins, kind: "ysws_import", idempotency_key: program.bonus_key(user),
                           reference: ship, note: "Joined from #{program.ysws_name}")
    end

    def credited?(user, program) = CoinTransaction.exists?(user_id: user.id, idempotency_key: program.bonus_key(user))
  end
end
