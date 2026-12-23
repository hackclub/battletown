module Bosses
  # The two things every writer of the boss chain shares: the chain lock and the defeat itself.
  #
  # THE LOCK. `lock!` takes a transaction-level advisory lock (released at commit or rollback, and fine behind transaction pooling). It is NOT
  # `SELECT ... WHERE ended_at IS NULL FOR UPDATE` on the live boss on purpose: when the live row is updated while a second caller waits for
  # it, PostgreSQL re-checks the WHERE on the updated row, finds `ended_at` set and returns ZERO rows (the successor was not in that
  # statement's snapshot). With the advisory lock the statement that reads the live boss runs AFTER the wait and sees the successor. Do not
  # "simplify" it back. The backstops that remain whatever the code does: the partial unique index `bosses_one_live`, the conditional UPDATE
  # in `record_defeat`, and RecordNotUnique rescued by the callers that can race (Spawn.ensure_live).
  #
  # Lock order everywhere: user -> project -> ship -> chain. Ships::Withdraw and Ships::Reject take it after the ship's own row (to read whether the
  # ship's boss has fallen: see `defeated?`); Approve and Project#discard! never take it. Code holding it never waits for a user, project or ship row lock (it only reads ships with aggregate selects), so there is no cycle.
  module Chain
    # Raised when the lock was not free in time. Ships::Submit turns it into its own Busy ("try again in a moment").
    class Busy < StandardError; end

    KEY = "bosses:chain".freeze
    DEFAULT_TIMEOUT = "5s".freeze

    class << self
      # How long to wait for the lock (a PostgreSQL interval like "5s"). Tests lower it; nothing else should touch it.
      attr_writer :lock_timeout

      def lock_timeout = @lock_timeout || DEFAULT_TIMEOUT

      # Waits for the chain lock, for at most `lock_timeout`, inside the caller's transaction (it raises if there is none: the lock would be
      # released at once). The caller's own lock_timeout is put back afterwards, so row locks taken later in the same transaction behave as before.
      def lock!
        connection = Boss.connection
        raise "Bosses::Chain.lock! needs an open transaction" unless connection.transaction_open?

        previous = connection.select_value("SHOW lock_timeout")
        connection.execute("SET LOCAL lock_timeout = #{connection.quote(lock_timeout)}")
        connection.execute("SELECT pg_advisory_xact_lock(hashtext(#{connection.quote(KEY)}))")
        connection.execute("SET LOCAL lock_timeout = #{connection.quote(previous)}")
        # Whatever this request read before it waited (the live boss, say) may be out of date now, and the query cache only learns of its own
        # connection's writes: everything read under the lock must come from the database.
        connection.clear_query_cache
        nil
      rescue ActiveRecord::LockWaitTimeout
        raise Busy, "the boss chain is busy"
      end

      # Takes the chain lock (see `lock!`) and tells whether this boss has been defeated, read fresh under it. Used by the ship transitions that give
      # hours back (Ships::Withdraw, Ships::Reject): the answer cannot change while the caller's transaction holds the lock, so a defeat that counts
      # the ship and the ship's withdrawal or rejection take turns. False for no boss (a draft, or a ship from before the chain).
      def defeated?(boss_id)
        return false unless boss_id

        lock!
        Boss.where(id: boss_id).where.not(defeated_at: nil).exists?
      end

      # Records the defeat of a boss that is still live: `defeated_at` and `ended_at` get the same instant, exactly once. Returns that instant
      # for the one caller whose UPDATE matched and nil for any other (somebody already ended the boss). The instant is `at`, but never before
      # the boss spawned (the database checks that). The caller creates the successor AT the returned instant, in the same transaction
      # (Spawn.after), so the chain is never without a live boss and the predecessor's `ended_at` equals the successor's `spawned_at`.
      def record_defeat(boss, at: Time.current)
        instant = [ at, boss.spawned_at ].max.round(6)
        changed = Boss.where(id: boss.id, ended_at: nil)
                      .update_all([ "defeated_at = :at, ended_at = :at, lock_version = lock_version + 1, updated_at = :at", { at: instant.utc } ])
        instant if changed == 1
      end
    end
  end
end
