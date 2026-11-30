module Bosses
  # Marks a boss defeated when its damage (the hours on the ships submitted in its window) has reached its health, and spawns the next
  # queued boss at that instant (Bosses::Spawn). Safe to call as often as you like, from any number of threads:
  #
  # - the work happens inside a row lock on the boss (read without its picture bytes, which `boss.with_lock` would reload), so
  #   concurrent callers take turns;
  # - the write is a conditional UPDATE ... WHERE defeated_at IS NULL, so `defeated_at` is set exactly once, and only the call that
  #   wins it reaches the spawn: one defeat, one successor;
  # - the spawn runs in a savepoint: if it fails for any reason the defeat is still recorded (the hourly sync's
  #   Spawn.fill_vacancy heals it);
  # - nothing here ever clears `defeated_at`, so a later correction that lowers the damage cannot un-defeat the boss or un-spawn the next.
  #
  # Returns true only for the call that actually recorded the defeat; `spawned` is then the boss that took over (nil: nobody queued).
  class CheckDefeat
    attr_reader :spawned

    def self.call(boss) = new(boss).call

    # Called after a ship is submitted (the only change that can raise the damage; a withdrawal, approval or rejection can only
    # lower it, and a defeat is never cleared, so those do not call this): checks the boss whose window the ship's `submitted_at`
    # falls in (see Bosses::Damage). The ship change has already committed, so a failure here must never fail it;
    # the damage is derived, not stored, so the next ship catches up.
    # Returns true when this ship's hours brought a boss down (Ships::Submit tells the live stage), false otherwise.
    def self.for_ship(ship)
      return false unless ship.submitted_at

      defeated = false
      Boss.without_art_content.where(defeated_at: nil).live_at(ship.submitted_at).find_each do |boss|
        check = new(boss)
        next unless check.call

        defeated = true
        Analytics::Product.boss_defeated(boss, ship)
        Analytics::Product.boss_spawned(check.spawned, ship) if check.spawned
      end
      defeated
    rescue StandardError => error
      Rails.logger.error("bosses.check_defeat failed error=#{error.class}")
      false
    end

    def initialize(boss)
      @boss = boss
      @spawned = nil
    end

    def call
      Boss.transaction do
        locked = Boss.without_art_content.lock.find(@boss.id)
        next false if locked.defeated_at.present?
        next false unless BossMath.defeated?(Damage.for(locked), locked.hp_seconds)

        now = Time.current.round(6)
        recorded = Boss.where(id: locked.id, defeated_at: nil).update_all(defeated_at: now, updated_at: now) == 1
        next false unless recorded

        locked.defeated_at = now
        spawn_successor(locked, now)
        refresh(Boss.without_art_content.find(locked.id))
        true
      end
    end

    private

    # In a savepoint: a failure here must never undo or block the defeat.
    def spawn_successor(locked, now)
      Boss.transaction(requires_new: true) { @spawned = Spawn.after(locked, at: now) }
    rescue StandardError => error
      @spawned = nil
      Rails.logger.error("bosses.spawn failed error=#{error.class}")
    end

    # Shows the caller's record the defeat (and the close, when the next boss spawned), without reloading it (a reload would read the
    # picture bytes).
    def refresh(fresh)
      @boss.defeated_at = fresh.defeated_at
      @boss.closed_at = fresh.closed_at
      @boss.lock_version = fresh.lock_version
      @boss.updated_at = fresh.updated_at
      @boss.clear_attribute_changes(%w[defeated_at closed_at lock_version updated_at])
    end
  end
end
