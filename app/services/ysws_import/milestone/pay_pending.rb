module YswsImport
  module Milestone
    # The catch-up scan behind `rake terra:pay_milestones`; modeled on Teams::PayPending. Pays everyone on Terra's list who has reached the line and has no ledger
    # row: people already past 10 approved hours when the list was loaded, people added to it after they crossed, and approvals whose handler failed. Safe to repeat
    # and to run from two places at once (Pay is idempotent). One bad person never stops the rest. Does nothing, and reads nothing, while the `terra_bonus` flag is off.
    module PayPending
      Result = Data.define(:scanned, :paid)

      module_function

      def scan
        return Result.new(scanned: 0, paid: 0) unless Features.enabled?(:terra_bonus)

        return Result.new(scanned: 0, paid: 0) unless YswsParticipant.exists?(ysws: PROGRAM)

        scanned = 0
        paid = 0
        Milestone.candidates.find_each do |user|
          next unless Milestone.listed?(user)

          scanned += 1
          result = ActiveRecord::Base.transaction(requires_new: true) { Pay.call(user) }
          paid += 1 if result.paid?
        rescue StandardError => error
          Rails.logger.error("terra: pay_milestones failed error=#{error.class}")
        end
        Result.new(scanned: scanned, paid: paid)
      end
    end
  end
end
