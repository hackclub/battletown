module Ships
  # Staff REJECTION of a submitted ship, under `ship.with_lock` with the status checked again. The reason (a preset and/or free text, at most 1000
  # characters in all) is shown to the teen. A rejected ship ends the project's shipping: its hours stay spent (`hours_spent`, and `Ship.window_taken`
  # counts every rejected ship), and the project cannot be shipped again (Project#rejected_ship, Ships::Submit::ProjectRejected). The softer outcome,
  # where the teen fixes things and ships the same hours again, is Ships::RequestChanges, which shares this service's lock and boss handling (`decide`).
  # Emits `ship_rejected.battletown` (ship_id only) after the change is saved. The boss is not re-checked: a rejected ship stops counting as damage,
  # which can only lower it, and a recorded defeat is never cleared.
  #
  # ONE HOUR HITS ONE BOSS, and changes needed never costs a player their hours. A changes-needed ship's hours are always given back. When its boss
  # had already been DEFEATED, the ship keeps its place in that boss's damage and slayer credit (`boss_counted`: a defeat is never undone), and the new
  # ship that carries the same hours deals no damage for them (`boss_hit_seconds`, frozen by Ships::Submit); only hours coded since hit the next boss.
  # The boss is read under the boss chain lock (after the ship's lock, the order of Ships::Submit), so a decision and the defeat that counts the ship
  # take turns. Raises Bosses::Chain::Busy when the lock was not free in time. REJECTING a ship also closes the project: its other open ships (a
  # draft, or a second waiting ship) are withdrawn with it.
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
      preset = "" unless config.reject_reasons.include?(preset)
      reason = [ preset.presence, note.to_s.squish.presence ].compact.join(": ")
      raise Invalid, "Give a reason: pick one or write a few words." if reason.empty?
      raise Invalid, "The reason can be up to #{Ship::REASON_MAX} characters (this one is #{reason.length})." if reason.length > Ship::REASON_MAX

      reason
    end

    def call(ship:, reviewer:, reason:, now: Time.current)
      decide(ship: ship, reviewer: reviewer, status: "rejected", reason: reason, todos: [], now: now)
    end

    # A rejected project is closed for good, so the project's other open ships go with it: a draft is discarded and a waiting ship is taken back. One whose
    # boss has fallen cannot be withdrawn (its hours counted for good: Ships::Withdraw::BossDefeated) and stays for a reviewer.
    def withdraw_others(ship)
      Ship.where(project_id: ship.project_id, status: Ship::OPEN_STATUSES).where.not(id: ship.id).order(:id).each do |other|
        Withdraw.call(ship: other)
      rescue Withdraw::BossDefeated
        next
      end
    end
    private_class_method :withdraw_others

    # The shared transition: `status` is "rejected" or "changes_needed"; `todos` is the changes-needed list (empty for a rejection).
    def decide(ship:, reviewer:, status:, reason:, todos:, now: Time.current)
      raise OwnShip if ship.user_id == reviewer&.id

      result = nil
      Ship.transaction do
        # A project can hold two open ships: lock them together, in id order, so two decisions on the same project cannot wait on each other.
        Ship.where(project_id: ship.project_id, status: Ship::OPEN_STATUSES).order(:id).lock.pluck(:id)
        ship.with_lock do
          next result = Result.new(status: :unavailable, ship: ship) unless ship.status_submitted?

          # Rejection spends the hours for good. Changes needed never does, even when the ship's boss has already fallen: the ship then keeps its
          # place in that boss's damage and slayer credit (`boss_counted`), and the hours go out again with the fix, dealing no second hit (Ships::Submit).
          spent = status == "rejected"
          counted = status == "changes_needed" && Bosses::Chain.defeated?(ship.boss_id)
          ship.update!(status: status, rejection_reason: reason, review_todos: todos, reviewer: reviewer, reviewed_at: now, hours_spent: spent, boss_counted: counted)
          result = Result.new(status: status.to_sym, ship: ship)
          withdraw_others(ship) if spent
        end
      end
      ActiveSupport::Notifications.instrument(result.rejected? ? "ship_rejected.battletown" : "ship_changes_needed.battletown", ship_id: ship.id) if result.decided?
      result
    end
  end
end
