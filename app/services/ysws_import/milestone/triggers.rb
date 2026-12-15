module YswsImport
  module Milestone
    # Pays the milestone when a ship is approved, without the approval code knowing; modeled on Teams::Triggers. Subscribed once at boot
    # (config/initializers/milestone_triggers.rb) to `ship_approved.battletown`, which Ships::Approve fires AFTER its transaction commits. Does nothing while the
    # `terra_bonus` flag is off, runs in a savepoint and swallows any error (logging only the class name), so a problem here can never break a staff approval;
    # Milestone::PayPending picks up what failed.
    module Triggers
      EVENT = "ship_approved.battletown".freeze

      module_function

      def subscribe!
        ActiveSupport::Notifications.subscribe(EVENT) do |*, payload|
          YswsImport::Milestone::Triggers.ship_approved(payload)
        end
      end

      def ship_approved(payload)
        return unless Features.enabled?(:terra_bonus)

        user_id = ::Ship.where(id: payload[:ship_id]).pick(:user_id)
        user = User.find_by(id: user_id)
        return unless user

        ActiveRecord::Base.transaction(requires_new: true) { Pay.call(user) }
      rescue StandardError => error
        Rails.logger.error("terra: milestone bonus for an approved ship failed error=#{error.class}")
      end
    end
  end
end
