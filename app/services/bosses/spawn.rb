module Bosses
  # The next boss spawns as soon as the old one is defeated.
  #
  # The next boss is the earliest QUEUED one (Boss.queued: staff created it ahead of time, it has not spawned, has not fallen and its
  # scheduled Friday has not come). It starts at full health: its window opens at the spawn instant (`spawned_at`) and the fallen boss's
  # window closes at the same instant (`closed_at`), so every ship is on exactly one boss. Ships submitted before the spawn never hit
  # the new boss; the ship that killed a boss counts for that boss only, and the damage past its health ("overkill") is shown on it and
  # never carried to the next (no overflow, by decision).
  #
  # Two entry points:
  #
  #   Spawn.after(boss, at:)     inside the transaction that records a defeat (Bosses::CheckDefeat holds the defeated boss's row lock)
  #   Spawn.fill_vacancy(now:)   the defeated boss had nobody queued, or a boss was added later: spawns it now. Safe to call as often as you
  #                              like (the admin after adding a boss, the hourly sync); it does nothing unless a defeated boss is waiting.
  #                              A live boss whose damage has already reached its health but whose defeat was never recorded (the ship's
  #                              own check failed, or the boss was created after the ships) is recorded as defeated first (Bosses::CheckDefeat),
  #                              so the page, the admin and the queue all agree that it fell.
  #
  # Only the IMMEDIATE successor of a defeated boss whose week is still on ever spawns early. Once the defeated boss's week is over the
  # schedule governs (a boss is never spawned "late", weeks after the fact). A boss that is not defeated escapes at the end of its week
  # as it always did and the next one starts on its scheduled Friday.
  #
  # Concurrency: every path takes the DEFEATED boss's row lock first and the successor's second, so two callers take turns, the second
  # sees `closed_at` set and spawns nothing: one successor per defeat. bosses_windows_no_overlap (the database) is the backstop that
  # refuses two live bosses whatever the code does.
  class Spawn
    # The smallest step the database keeps; the spawn is this far after the last ship it must not take (see `instant`).
    MICROSECOND = 0.000001

    # The boss the stage is waiting to replace right now: the latest boss to have started, when it is down (recorded, or with the hits to fall
    # that nothing recorded yet), its week is still on and nobody has taken over. nil otherwise. A plain read (no lock, no write): the admin
    # pages use it to say "the stage is waiting for a boss" instead of "when the current boss falls".
    def self.waiting_boss(now: Time.current)
      latest = Boss.without_art_content.where("#{Boss::WINDOW_START_SQL} <= ?", now.utc).order(Arel.sql("#{Boss::WINDOW_START_SQL} DESC")).first
      return unless latest && latest.closed_at.nil? && now < latest.window_ends_at

      latest if latest.defeated_at || BossMath.defeated?(Damage.for(latest), latest.hp_seconds)
    end

    # `boss` is the defeated boss, already row-locked by the caller inside a transaction. Returns the spawned boss, or nil when nothing spawns.
    def self.after(boss, at: Time.current) = new(boss, at).call

    # A defeated boss that is waiting (its window open, no successor yet) gets the earliest queued boss now. Returns the boss or nil.
    def self.fill_vacancy(now: Time.current)
      now = now.round(6)
      Boss.transaction do
        # The latest boss to have started, locked even when it is not defeated: a defeat that is being recorded finishes first, so a boss
        # added at the same moment is seen by one of the two.
        latest = Boss.without_art_content.where("#{Boss::WINDOW_START_SQL} <= ?", now).order(Arel.sql("#{Boss::WINDOW_START_SQL} DESC")).lock.first
        next unless latest && latest.closed_at.nil? && now < latest.window_ends_at

        latest.defeated_at ? after(latest, at: now) : record_missed_defeat(latest)
      end
    end

    # The boss is live and already has the hits to fall, but nothing recorded it: record the defeat (which spawns the next boss, when one is
    # queued). Returns the spawned boss or nil. Does nothing for a boss that is still standing.
    def self.record_missed_defeat(boss)
      return unless BossMath.defeated?(Damage.for(boss), boss.hp_seconds)

      check = CheckDefeat.new(boss)
      check.call
      check.spawned
    end
    private_class_method :record_missed_defeat

    def initialize(boss, at)
      @boss = boss
      @at = at.round(6)
    end

    def call
      return if @boss.closed_at.present? # it has its successor already
      return unless @boss.defeated_at.present? && @at < @boss.window_ends_at # a spawn is never into the past: the scheduled boss is live

      successor = Boss.without_art_content.queued(@at).lock.first # FOR UPDATE: an admin edit in flight finishes first
      return unless successor

      instant = spawn_instant
      return unless instant < @boss.window_ends_at

      # Order matters for bosses_windows_no_overlap: shrink the fallen boss first, then start the new one. lock_version is bumped on
      # purpose, so an admin who opened the new boss's form before it spawned gets "someone else changed it" instead of editing the
      # health of a live boss.
      closed = Boss.where(id: @boss.id, closed_at: nil).update_all([ "closed_at = ?, lock_version = lock_version + 1, updated_at = ?", instant, @at ])
      raise ActiveRecord::RecordNotSaved, "the defeated boss was closed by someone else" unless closed == 1

      started = Boss.where(id: successor.id, spawned_at: nil).update_all([ "spawned_at = ?, lock_version = lock_version + 1, updated_at = ?", instant, @at ])
      raise ActiveRecord::RecordNotSaved, "the next boss was started by someone else" unless started == 1

      Boss.without_art_content.find(successor.id)
    end

    private

    # Now (never before the defeat itself: a caller that took its clock before it waited for the fallen boss's lock can be earlier than a
    # defeat that was recorded meanwhile), and strictly after the last ship the fallen boss has taken: under a frozen clock (tests) the killing ship's `submitted_at`
    # can equal now, and a window is half open, so without this the ship that killed the boss would fall on the new one.
    def spawn_instant
      floor = [ @at, @boss.defeated_at.round(6) ].max
      last_hit = Damage.ships_in(@boss).maximum(:submitted_at)
      return floor unless last_hit

      [ floor, (last_hit + MICROSECOND).round(6) ].max
    end
  end
end
