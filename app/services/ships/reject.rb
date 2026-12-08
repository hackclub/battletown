module Ships
  # Staff REJECTION of a submitted ship, under `ship.with_lock` with the status checked again. The reason (a preset and/or free text, at most 1000
  # characters in all) is shown to the teen. A rejected ship ends the project's shipping: its hours stay spent (`hours_spent`, and `Ship.window_taken`
  # counts every rejected ship), and the project cannot be shipped again (Project#rejected_ship, Ships::Submit::ProjectRejected). The softer outcome,
  # where the teen fixes things and ships the same hours again, is Ships::RequestChanges, which shares this service's lock and boss handling (`decide`).
  # Emits `ship_rejected.battletown` (ship_id only) after the change is saved. The boss is not re-checked: a rejected ship stops counting as damage,
  # which can only lower it, and a recorded defeat is never cleared.
  #
  # ONE HOUR HITS ONE BOSS. For a CHANGES-NEEDED ship the hours are given back, except when the ship's boss has already been DEFEATED: its hours were part
  # of the damage that brought the boss down, so they are not given back (`hours_spent`) and the player cannot ship them again onto the next boss. No
  # coins were paid (only approval pays), so the player loses the hours' coins and nothing else. The boss is read under the boss chain lock (after the
  # ship's lock, the order of Ships::Submit), so a decision and the defeat that counts the ship take turns. Raises Bosses::Chain::Busy when the lock was
  # not free in time.
  module Reject
    class Invalid < ArgumentError; end

    # Staff can never reject their own ship either (a kind of Invalid, so the friendly message reaches the admin).
    class OwnShip < Invalid
      def initialize(message = Approve::OWN_SHIP_MESSAGE) = super
    end

    # `status` is :rejected, :changes_needed, or :unavailable (the ship was no longer waiting).
    Result = Data.define(:status, :ship) do
      def rejected? = status == :rejected
      def changes_needed? = status == :changes_needed
      def decided? = rejected? || changes_needed?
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
      decide(ship: ship, reviewer: reviewer, status: "rejected", reason: reason, todos: [], now: now)
    end

    # The shared transition: `status` is "rejected" or "changes_needed"; `todos` is the changes-needed list (empty for a rejection).
    def decide(ship:, reviewer:, status:, reason:, todos:, now: Time.current)
      raise OwnShip if ship.user_id == reviewer&.id

      result = nil
      ship.with_lock do
        next result = Result.new(status: :unavailable, ship: ship) unless ship.status_submitted?

        spent = status == "rejected" || Bosses::Chain.defeated?(ship.boss_id)
        ship.update!(status: status, rejection_reason: reason, review_todos: todos, reviewer: reviewer, reviewed_at: now, hours_spent: spent)
        result = Result.new(status: status.to_sym, ship: ship)
      end
      ActiveSupport::Notifications.instrument(result.rejected? ? "ship_rejected.battletown" : "ship_changes_needed.battletown", ship_id: ship.id) if result.decided?
      result
    end
  end
end
