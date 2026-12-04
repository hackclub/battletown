module UnifiedYsws
  # Queues an approved ship for the Unified YSWS push, without the approval code knowing: subscribed once at boot
  # (config/initializers/unified_ysws_triggers.rb) to `ship_approved.battletown`, which Ships::Approve fires AFTER its transaction commits, so the
  # status, the hours and the coins are already safe. The handler does nothing while the `unified_airtable` flag is off, runs in a savepoint and
  # swallows any error (logging only the class name), so a problem here can never break a staff approval or its coins; `rake unified:backfill`
  # picks up what failed. A duplicate event queues nothing twice (one outbox row per ship).
  module Triggers
    EVENT = "ship_approved.battletown".freeze

    module_function

    def subscribe!
      ActiveSupport::Notifications.subscribe(EVENT) do |*, payload|
        UnifiedYsws::Triggers.ship_approved(payload)
      end
    end

    def ship_approved(payload)
      return unless UnifiedYsws::Push.enabled?

      ship = Ship.includes(:user).find_by(id: payload[:ship_id])
      return unless ship

      ActiveRecord::Base.transaction(requires_new: true) { UnifiedYsws::Push.enqueue(ship) }
    rescue StandardError => error
      Rails.logger.error("unified.airtable: queueing an approved ship failed error=#{error.class}")
    end
  end
end
