module Bosses
  # `bin/rails bosses:cutover`: the operator step right after release 1 of the boss chain is fully rolled out. Idempotent (a second run changes
  # nothing), in one transaction under the chain lock.
  #
  # 1. Ships submitted by old pods mid-rollout (no `boss_id`) are put on the boss whose old window held them, and merch claims written by old
  #    pods (no `week_starts_on`) get their week: the same SQL the migrations ran, so there is one definition of each. One claim per person per
  #    week is a unique index, and during the rollout an old pod's claim (boss, no week) and a new pod's claim (week, no boss) can cover the SAME
  #    week for the same person. The claim that already holds the week keeps it (it is what the new code and the player see, and a re-run can
  #    never move it); the old pod's duplicate is NOT given the week, NOT deleted and NOT edited: it stays as written (boss, no week) and is
  #    counted in `claims_conflicting`, so staff can see both rows and decide (the player claimed that week twice). A re-run finds the week
  #    held again and skips it, so the step never fails and never changes the same row twice. Release 2 refuses to run while one is left.
  # 2. The legacy live boss (a boss from before the chain: it still has `starts_on`) is HANDED OVER: its `ended_at` is set to now and it stays
  #    undefeated ("Ended before the chain"). Its damage so far was dealt at 1 HP an hour; new ships would hit it at the new multiplier on the
  #    same bar, a mixed scale nobody could explain, and it would have escaped at the end of its Thursday anyway. Its ships stay on it (history,
  #    merch and analytics unchanged) and nobody earns a slayer badge for it. Skipping this step lets it ride until it falls (open question 3).
  # 3. The settings row and the default names are seeded (Bosses::Seed.prepare) and Spawn.ensure_live creates the first chain boss at full health.
  #
  # `Spawn.ensure_live` in the hourly sync never ends a legacy boss: only this explicit step does.
  module Cutover
    Result = Data.define(:ships_backfilled, :claims_backfilled, :claims_conflicting, :handed_over, :boss)

    LEGACY_LIVE = "starts_on IS NOT NULL".freeze

    # Appended to the migration's claim backfill (it ends in its WHERE clause): skip a claim whose week somebody already holds.
    WEEK_NOT_HELD = <<~SQL.squish.freeze
      AND NOT EXISTS (SELECT 1 FROM merch_claims held WHERE held.user_id = merch_claims.user_id AND held.week_starts_on = bosses.starts_on)
    SQL

    # Old-pod claims still without a week that belong to a legacy boss: after the backfill these are exactly the ones whose week is held.
    CLAIMS_CONFLICTING = <<~SQL.squish.freeze
      SELECT COUNT(*) FROM merch_claims JOIN bosses ON bosses.id = merch_claims.boss_id
      WHERE merch_claims.week_starts_on IS NULL AND bosses.starts_on IS NOT NULL
    SQL

    module_function

    def call(now: Time.current)
      now = now.round(6)
      Boss.transaction do
        Chain.lock!
        connection = Boss.connection
        ships = connection.update(migration_sql("BossChain", :backfill_ships_sql))
        claims = connection.update("#{migration_sql('AddWeekStartsOnToMerchClaims', :backfill_sql)} #{WEEK_NOT_HELD}")
        conflicting = connection.select_value(CLAIMS_CONFLICTING).to_i
        handed_over, instant = hand_over_legacy_boss(now)
        # A boss that ends without a defeat frees its held coins too (Coins::Hold), after this transaction commits. The rake task also reconciles, as this process ends now.
        Coins::Hold.release_after_commit(Boss.find(handed_over)) if handed_over
        Seed.prepare
        spawned = Spawn.ensure_live(now: instant || now)
        Result.new(ships_backfilled: ships, claims_backfilled: claims, claims_conflicting: conflicting, handed_over: handed_over, boss: spawned || Current.live)
      end
    end

    # The id of the legacy boss that was ended and the instant it ended, or nil when there was none (a second run). A boss that went live early
    # for the earliest time zone has a `spawned_at` (its Friday 00:00 UTC) that is still ahead of `now`; it ends no earlier than it began (the
    # database checks that) and its successor starts at that same instant, as after every defeat.
    def hand_over_legacy_boss(now)
      legacy = Boss.live.where(LEGACY_LIVE).first
      return unless legacy

      instant = [ now, legacy.spawned_at ].compact.max.round(6)
      ended = Boss.where(id: legacy.id, ended_at: nil).update_all([ "ended_at = :at, lock_version = lock_version + 1, updated_at = :at", { at: instant.utc } ])
      [ legacy.id, instant ] if ended == 1
    end

    # The data steps live as class-level SQL on the migrations; loading the file defines the class without running anything.
    def migration_sql(class_name, method)
      load_migration(class_name) unless Object.const_defined?(class_name)
      Object.const_get(class_name).public_send(method)
    end

    def load_migration(class_name)
      path = Dir[Rails.root.join("db/migrate/*_#{class_name.underscore}.rb")].first or raise ArgumentError, "migration for #{class_name} not found"
      require path
    end
    private_class_method :hand_over_legacy_boss, :migration_sql, :load_migration
  end
end
