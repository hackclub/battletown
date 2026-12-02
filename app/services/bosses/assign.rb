module Bosses
  # Puts a submitted ship on a boss and finds out whether it killed it, in the SAME transaction as the ship's own save (Ships::Submit calls
  # both steps after the user and project locks, so the lock order is user -> project -> ship -> chain).
  #
  #   Bosses::Assign.attach(ship)    before the ship is saved: takes the chain lock, stamps `boss_id` (the live boss at this moment) and
  #                                  `damage_multiplier_milli` (what this ship deals, fixed from now on)
  #   Bosses::Assign.settle(ship)    after the ship is saved, still under the lock: has the boss taken enough damage to fall? If so it is
  #                                  defeated and its successor created, together
  #
  # Both happen under one chain lock, so two ships submitted at once see each other in order: the one that crosses the health kills the boss
  # and the next one lands on the successor, never on a dead boss. A ship can never hit two bosses: a rejected ship's hours go onto a NEW ship
  # when fixed and shipped again, stamped with whichever boss is live then.
  #
  # If the defeat fails (any error, the spawn included) the savepoint takes the half-written defeat with it, the failure is logged by class name
  # only, and the ship stays submitted and attached. Damage is derived, so the next ship's settle, the hourly Spawn.ensure_live or the admin's
  # Start button finds the kill again; until then the boss can sit at 100% unrecorded, which the admin dashboard warns about.
  #
  # What the caller does AFTER the transaction commits (never inside it): analytics from the Outcome, then Bosses::Live.ship_submitted.
  module Assign
    # `boss` is the boss the ship hit (as it is now: defeated when `defeated?`), `successor` the boss that took over, `failed?` true when the
    # defeat could not be recorded.
    Outcome = Data.define(:boss, :defeated, :successor, :failed) do
      def defeated? = defeated
      def failed? = failed
    end

    module_function

    # Raises Chain::Busy when the lock is not free in time. Starts the chain (a first boss) when none exists, so a ship is never without one.
    def attach(ship)
      Chain.lock!
      boss = Boss.live.first || Spawn.after(nil, at: Time.current)
      ship.boss_id = boss.id
      ship.damage_multiplier_milli = Multiplier.for(boss, at: ship.submitted_at)
      ship.boss_required = true
      boss
    end

    def settle(ship, now: Time.current)
      boss = Boss.find(ship.boss_id)
      check = CheckDefeat.new(boss)
      defeated = check.call(at: now)
      Outcome.new(boss: boss, defeated: defeated, successor: check.spawned, failed: false)
    rescue StandardError => error
      Rails.logger.error("bosses.defeat failed error=#{error.class}")
      Outcome.new(boss: boss, defeated: false, successor: nil, failed: true)
    end
  end
end
