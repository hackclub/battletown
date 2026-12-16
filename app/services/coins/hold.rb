module Coins
  # Coins that wait for the boss. With the Flipper flag `coin_hold` on, the coins a staff approval earns (the base and streak coins, the quest bonus and, a
  # little later, the team bonus) are not written to the ledger while the boss the ship hit is still alive: each becomes a CoinHold with the ledger row's own
  # kind, amount, reference, note, creator and idempotency key. When that boss ends (defeated, or ended some other way) every hold tied to it is released:
  # the real ledger row is written, so everything downstream (balance, shop, history) sees exactly what an instant credit would have written.
  #
  # DECIDING (`holding?`). The ship must have a boss, the boss must be live, and the flag must be on for the player. The boss is read under the chain lock
  # (Bosses::Chain), which the approval's transaction then keeps until it commits: a defeat cannot commit between the read and the hold, so a hold is
  # always written either before the defeat (and its release finds it) or not at all (the boss had ended, so the coins are credited at once). Lock order
  # stays user, ship, chain, as in Ships::Withdraw. A ship with no boss, or one whose boss has ended, is credited at once, exactly as before.
  #
  # RELEASING. One transaction per player under the same user lock the approval takes, rows picked FOR UPDATE, written through Coins::Ledger with the
  # hold's own key, so a second or a concurrent release finds the row and writes nothing. It never looks at the flag: turning the flag off must not
  # strand coins that are already held. `release_boss` is what the defeat's after-commit job runs, `reconcile` the backstop that finds any hold whose
  # boss has ended (the hourly hackatime:sync, `rake coins:release_holds`).
  module Hold
    module_function

    # Whether this ship's coins are held right now. Needs an open transaction (it takes the chain lock).
    def holding?(ship)
      return false unless ship.boss_id && Features.enabled?(:coin_hold, ship.user)

      Bosses::Chain.lock!
      Boss.live.exists?(id: ship.boss_id)
    end

    # What every ship-tied credit calls instead of Coins::Ledger.credit: the ledger row (a CoinTransaction), or a CoinHold when the coins wait for the boss.
    # `ship` is the ship record; any other reference, or none, always goes straight to the ledger.
    def credit(user:, amount:, kind:, idempotency_key:, ship: nil, reference: ship, note: nil, created_by: nil, ship_quest: nil)
      return Ledger.credit(user: user, amount: amount, kind: kind, idempotency_key: idempotency_key, reference: reference, note: note, created_by: created_by) unless ship.is_a?(Ship) && holding?(ship)

      existing = CoinTransaction.find_by(user_id: user.id, idempotency_key: idempotency_key)
      return existing if existing

      CoinHold.find_by(idempotency_key: idempotency_key) || CoinHold.create!(user: user, ship: ship, boss_id: ship.boss_id, ship_quest: ship_quest, kind: kind.to_s, amount: amount,
                                                                              idempotency_key: idempotency_key, reference_type: ship.class.name, reference_id: ship.id,
                                                                              note: note&.first(CoinTransaction::NOTE_MAX), created_by: created_by)
    end

    # Some player's release failed; the others went through. The job retries on it, and the reconcile tries again later.
    class PartialRelease < StandardError; end

    # Releases every waiting hold of one boss that has ended. Returns how many holds were released. One player's failure is logged (class name only) and
    # never stops the rest; it raises PartialRelease at the end so the caller knows to try again.
    def release_boss(boss)
      return 0 unless boss&.ended_at

      failed = 0
      released = CoinHold.waiting.where(boss_id: boss.id).distinct.pluck(:user_id).sum do |user_id|
        release_user(user_id, boss_id: boss.id)
      rescue StandardError => error
        Rails.logger.error("coin_hold: release failed error=#{error.class}")
        failed += 1
        0
      end
      raise PartialRelease, "#{failed} players are still waiting" if failed.positive?

      released
    end

    # Releases the waiting holds of one player whose boss has ended (only `boss_id`'s, when given). Returns how many were released.
    def release_user(user_id, boss_id: nil)
      user = User.find_by(id: user_id)
      return 0 unless user

      user.with_lock do
        scope = CoinHold.waiting.where(user_id: user.id).joins(:boss).merge(Boss.where.not(ended_at: nil))
        scope = scope.where(boss_id: boss_id) if boss_id
        holds = scope.order(:id).lock("FOR UPDATE OF coin_holds").to_a
        holds.each { |hold| release_one(user, hold) }
        holds.size
      end
    end

    # Every waiting hold whose boss has ended, whatever the flag says. The backstop for a release that did not run.
    def reconcile
      Boss.where.not(ended_at: nil).where(id: CoinHold.waiting.select(:boss_id)).find_each.sum do |boss|
        release_boss(boss)
      rescue PartialRelease
        0 # logged already; the next run tries again
      end
    end

    # What a player has waiting: { total:, bosses: [[boss, coins], ...] } with the oldest boss first. Empty when nothing waits.
    Summary = Data.define(:total, :bosses) do
      def any? = total.positive?
      def boss_names = bosses.map { |boss, _| boss.name }

      # "31 coins arrive when Gary is defeated": the one sentence every screen and message uses for what waits.
      def text = Hold.arrival_text(total, boss_names)
    end

    NONE = Summary.new(total: 0, bosses: [].freeze)

    # What waits for the boss, for the screens. Empty with the flag off (an emergency stop: the screens go back to what they were, nothing is lost, and releasing still
    # runs), and it costs no query then.
    def summary(user)
      return NONE unless enabled?(user)

      rows = CoinHold.waiting.where(user_id: user.id).includes(:boss).group_by(&:boss)
      return NONE if rows.empty?

      Summary.new(total: rows.values.flatten.sum(&:amount), bosses: rows.map { |boss, holds| [ boss, holds.sum(&:amount) ] }.sort_by { |boss, _| boss.number })
    end

    # "31 coins arrive when Gary is defeated", "1 coin arrives when Gary and Mo are defeated". The names are the bosses' own.
    def arrival_text(amount, boss_names)
      names = Array(boss_names).to_sentence
      verb = amount == 1 ? "arrives" : "arrive"
      "#{Dms::Words.count(amount, 'coin')} #{verb} when #{names.presence || 'the boss'} #{Array(boss_names).size > 1 ? 'are' : 'is'} defeated"
    end

    # Whether new approvals hold their coins for this player (the flag): what the screens that look ahead (the ship form, the pop-up, the pace) say.
    def enabled?(user = nil) = Features.enabled?(:coin_hold, user)

    def release_one(user, hold)
      entry = Ledger.credit(user: user, amount: hold.amount, kind: hold.kind, idempotency_key: hold.idempotency_key,
                            reference: (hold.reference_type ? [ hold.reference_type, hold.reference_id ] : nil), note: hold.note, created_by: hold.created_by)
      hold.update_columns(released_at: Time.current, coin_transaction_id: entry.id)
      hold.ship_quest&.update!(coin_transaction: entry)
    end

    # The job's entry point after a defeat: runs once the defeat's own transaction has committed, so a failure here can never undo or block it.
    def release_after_commit(boss)
      ActiveRecord.after_all_transactions_commit do
        ReleaseCoinHoldsJob.perform_later(boss.id)
      rescue StandardError => error
        Rails.logger.error("coin_hold: could not queue the release error=#{error.class}")
      end
    end
    private_class_method :release_one
  end
end
