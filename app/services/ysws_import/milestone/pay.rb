module YswsImport
  module Milestone
    # Pays the milestone bonus to ONE person, once. Called after an approval (Triggers) and by the catch-up scan (PayPending); modeled on Teams::PayShip. Under the
    # person's row lock it checks, from the database, that the flag is on, they are on Terra's list, and their approved hours have reached the line, then writes
    # the ledger row through Coins::Ledger, which is idempotent on the key (and so is the unique index): two workers, two approvals at once, or the trigger and the
    # scan together credit once. The row's reference is the ship whose approval crossed the line. Returns a Result whose status is :disabled, :not_listed,
    # :below, :already_paid or :paid.
    module Pay
      Result = Data.define(:status, :coins) do
        def paid? = status == :paid
      end

      module_function

      def call(user)
        return result(:disabled) unless Features.enabled?(:terra_bonus)

        user.with_lock do
          next result(:not_listed) unless Milestone.listed?(user)
          next result(:already_paid) if Milestone.paid?(user)
          next result(:below) if Milestone.approved_seconds(user) < Milestone.config.seconds

          Coins::Ledger.credit(user: user, amount: Milestone.config.coins, kind: KIND, idempotency_key: Milestone.key(user), reference: crossing_ship(user),
                               note: "From Terra: #{Milestone.config.hours} hours shipped", created_by: KIND)
          result(:paid, Milestone.config.coins)
        end
      end

      # The approved ship (oldest first) whose hours took the running total to the line, or nil.
      def crossing_ship(user)
        total = 0
        ::Ship.where(user_id: user.id, status: "approved").where.not(approved_seconds: nil).order(Arel.sql("reviewed_at ASC NULLS LAST"), :id).find do |ship|
          (total += ship.approved_seconds) >= Milestone.config.seconds
        end
      end

      def result(status, coins = 0) = Result.new(status: status, coins: coins)
    end
  end
end
