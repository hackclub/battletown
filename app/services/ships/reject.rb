module Ships
  # Staff rejection of a submitted ship, under `ship.with_lock` with the status checked again. The reason (a preset
  # and/or free text, at most 1000 characters in all) is shown to the teen. The window is not consumed: a rejected
  # ship's hours are free again, so the project can be fixed and shipped as a NEW ship for the same window.
  # Emits `ship_rejected.battletown` (ship_id only) after the change is saved. The boss is not re-checked: a rejected
  # ship stops counting as damage, which can only lower it, and a recorded defeat is never cleared.
  #
  # ONE HOUR HITS ONE BOSS. The exception: when the ship's boss has already been DEFEATED, the ship's hours were part of the damage that brought it
  # down, so they are not given back (`hours_spent`): Ships::Window keeps them covered and the player cannot ship them again onto the next boss.
  # No coins were paid (only approval pays), so the player loses the hours' coins and nothing else; the reviewer is told before rejecting (the
  # admin ship page) and the teen is told on the ship page. The boss is read under the boss chain lock (after the ship's lock, the order of
  # Ships::Submit), so a rejection and the defeat that counts the ship take turns: rejected first, the ship no longer counts toward the
  # defeat and the hours are free as usual; defeat first, the hours are spent. Raises Bosses::Chain::Busy when the lock was not free in time.
  module Reject
    class Invalid < ArgumentError; end

    # Staff can never reject their own ship either (a kind of Invalid, so the friendly message reaches the admin).
    class OwnShip < Invalid
      def initialize(message = Approve::OWN_SHIP_MESSAGE) = super
    end

    Result = Data.define(:status, :ship) do
      def rejected? = status == :rejected
    end

    module_function

    # Joins a preset and extra text into the stored reason; raises Invalid when empty or longer than 1000 characters.
    def reason_from(preset:, note:, config: Config.current)
      preset = preset.to_s.squish
      preset = "" unless config.rejection_reasons.include?(preset)
      reason = [ preset.presence, note.to_s.squish.presence ].compact.join(": ")
      raise Invalid, "Give a reason: pick one or write a few words." if reason.empty?
      raise Invalid, "The reason can be up to #{Ship::REASON_MAX} characters (this one is #{reason.length})." if reason.length > Ship::REASON_MAX

      reason
    end

    def call(ship:, reviewer:, reason:, now: Time.current)
      raise OwnShip if ship.user_id == reviewer&.id

      result = nil
      ship.with_lock do
        next result = Result.new(status: :unavailable, ship: ship) unless ship.status_submitted?

        ship.update!(status: "rejected", rejection_reason: reason, reviewer: reviewer, reviewed_at: now, hours_spent: Bosses::Chain.defeated?(ship.boss_id))
        result = Result.new(status: :rejected, ship: ship)
      end
      ActiveSupport::Notifications.instrument("ship_rejected.battletown", ship_id: ship.id) if result.rejected?
      result
    end
  end
end
