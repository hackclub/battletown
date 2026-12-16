module Bosses
  # Records the defeat of a boss whose damage has reached its health and creates its successor in the same transaction: either both happen or
  # neither does. Used by Bosses::Assign (the ship that kills the boss) and Spawn.ensure_live (a defeat nobody recorded). Safe to call as often as
  # you like, from any number of threads:
  #
  # - it takes the chain lock (Bosses::Chain), so concurrent callers take turns and the second sees the successor, not the dead boss;
  # - the write is a conditional UPDATE ... WHERE ended_at IS NULL (Chain.record_defeat), so only the caller that wins it reaches the spawn;
  # - it runs in a savepoint (`requires_new`), so a failure anywhere, the spawn included, takes the half-written defeat with it;
  # - the boss's held coins are released by a job queued after the commit (Coins::Hold.release_after_commit), and by the reconcile if that job is lost;
  # - nothing here ever clears a defeat, so a later correction that lowers the damage cannot un-defeat a boss or remove its successor.
  #
  # `call` returns true only for the call that recorded the defeat; `spawned` is then the boss that took over. It raises whatever failed.
  class CheckDefeat
    attr_reader :spawned

    def self.call(boss, at: Time.current) = new(boss).call(at: at)

    def initialize(boss)
      @boss = boss
      @spawned = nil
    end

    def call(at: Time.current)
      Boss.transaction(requires_new: true) do
        Chain.lock!
        live = Boss.live.find_by(id: @boss.id) # read after the lock: a boss another caller just ended is not live any more
        next false unless live && BossMath.defeated?(Damage.for(live), live.hp_seconds)

        instant = Chain.record_defeat(live, at: at)
        next false unless instant

        @spawned = Spawn.after(live, at: instant)
        refresh
        # The coins held for this boss (Coins::Hold) are released once this transaction, and any transaction around it, has committed: never inside it, so a
        # failure there cannot undo or block the defeat, and the user locks it takes never wait behind the chain lock (order: user, ship, chain).
        Coins::Hold.release_after_commit(live)
        true
      end
    end

    private

    # Shows the caller's record the defeat without reloading it.
    def refresh
      fresh = Boss.find(@boss.id)
      @boss.assign_attributes(defeated_at: fresh.defeated_at, ended_at: fresh.ended_at, lock_version: fresh.lock_version, updated_at: fresh.updated_at)
      @boss.clear_attribute_changes(%w[defeated_at ended_at lock_version updated_at])
    end
  end
end
